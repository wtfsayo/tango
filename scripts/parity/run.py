#!/usr/bin/env python3
"""Differential parity orchestrator for Origami imports (reference vs Tango)."""
import argparse, hashlib, json, math, os, pwd, re, resource, secrets, shutil, signal, sqlite3, stat, subprocess, sys, time
import zlib
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PAIR_LIMIT, FILE_LIMIT, INPUT_LIMIT, PREVIEW_LIMIT, STDERR_LIMIT = 32 << 20, 128 << 20, 256 << 20, 16 << 20, 4096

SCHEMA = """
CREATE TABLE IF NOT EXISTS orchestrator_runs (run_id TEXT PRIMARY KEY, started_at TEXT, finished_at TEXT, examples_dir TEXT, reference_exe TEXT, reference_sha256 TEXT, tango_exe TEXT, tango_sha256 TEXT, traces_sha256 TEXT, schedule_source TEXT, color_mode TEXT, capture_mode TEXT, random_seed INTEGER, sandbox_profile TEXT, discovered_count INTEGER, expect_count INTEGER, status TEXT, exit_code INTEGER, notes TEXT);
CREATE TABLE IF NOT EXISTS captures (
    case_id TEXT, side TEXT, frame INTEGER, metadata TEXT NOT NULL, rgba_sha256 TEXT NOT NULL,
    PRIMARY KEY (case_id, side, frame)
);
CREATE TABLE IF NOT EXISTS images (sha256 TEXT PRIMARY KEY, rgba_zlib BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS invocations (
    case_id TEXT, side TEXT, sandbox_profile TEXT, exit_code INTEGER, stderr TEXT, error TEXT,
    PRIMARY KEY (case_id, side)
);
CREATE TABLE IF NOT EXISTS orchestrator_inputs (run_id TEXT, stem TEXT, source_path TEXT, origami_sha256 TEXT, origami_bytes INTEGER, preview_path TEXT, preview_sha256 TEXT, preview_bytes INTEGER, PRIMARY KEY (run_id, stem));
CREATE TABLE IF NOT EXISTS orchestrator_cases (run_id TEXT, case_id TEXT, stem TEXT, trace TEXT, schedule_path TEXT, schedule_sha256 TEXT, frame_count INTEGER, origami_sha256 TEXT, json_repeatable INTEGER, rgba_repeatable INTEGER, repeatable INTEGER, repeat_first_frame INTEGER, repeat_detail TEXT, repeat_pair_dir TEXT, tango_json_repeatable INTEGER, tango_rgba_repeatable INTEGER, tango_repeatable INTEGER, tango_repeat_first_frame INTEGER, tango_repeat_detail TEXT, tango_repeat_pair_dir TEXT, nonrepeatable_side TEXT, parity INTEGER, parity_status TEXT, parity_first_frame INTEGER, parity_detail TEXT, parity_pair_dir TEXT, parity_error TEXT, ref1_identity TEXT, ref2_identity TEXT, tango_identity TEXT, tango2_identity TEXT, status TEXT, blocked_reason TEXT, failure_reason TEXT, workdir TEXT, ref_stderr TEXT, tango_stderr TEXT, PRIMARY KEY (run_id, case_id));
"""

# Every case runs each capture program twice; the *2 run is the repeatability check for its side.
CAPTURE_LABELS = ("ref1", "ref2", "tango", "tango2")
# (side, orchestrator_cases column prefix, first label, second label)
REPEAT_SIDES = (("reference", "", "ref1", "ref2"), ("tango", "tango_", "tango", "tango2"))

SBPL_TEMPLATE = """(version 1)
(allow default)
(deny network-outbound)
(deny network-inbound)
(deny network-bind)
(deny file-write*)
(allow file-write* (subpath {invocation}))
(allow file-write* (literal "/dev/null"))
{deny_reads}
(allow file-read* (subpath {inputs}))
(allow file-read* (literal {schedule}))
(allow file-read* (subpath {invocation}))
(allow file-read* (literal {exe}))
(allow file-read* (subpath {exe_dir}))
{extra_reads}
{deny_mach}
(deny process-fork)
(deny process-exec)
(allow process-exec (literal {exe}))
"""

LIMITATIONS = (
    "sandbox-exec: default-allow reads (broad system reads remain), deny network inbound/outbound/bind, deny writes outside private invocation, "
    "deny keychain/LaunchServices/trustd Mach lookups, deny process-fork and all exec except exact binary; other Mach services/devices not isolated; "
    "real home, /Users, /Volumes, /private/tmp, /private/var/root, /Library/Keychains, /Network denied for reads except staged inputs/schedule, current invocation, binary resources. "
    "macOS ps reports sess/sid as 0 for session leaders; ownership checks use recorded pid/uid/ppid/pgid/birth."
)


class AmbiguousChild(RuntimeError):
    pass


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def safe_name(value):
    base = re.sub(r"[^A-Za-z0-9._-]+", "_", value).strip("._")[:80] or "case"
    return f"{base}-{hashlib.sha1(value.encode()).hexdigest()[:8]}"


def tail_bytes(handle, limit=STDERR_LIMIT):
    try:
        size = handle.seek(0, os.SEEK_END)
        handle.seek(max(0, size - limit))
        return handle.read(limit).decode("utf-8", "replace")
    except OSError:
        return ""


def copy_verified(source, target, expected_sha):
    shutil.copyfile(source, target)
    os.chmod(target, 0o600)
    if sha256_file(target) != expected_sha:
        raise RuntimeError(f"staged copy hash mismatch for {source}")


def file_diff(path_a, path_b):
    offset = 0
    with path_a.open("rb") as fa, path_b.open("rb") as fb:
        while True:
            ca, cb = fa.read(65536), fb.read(65536)
            if not ca and not cb:
                return None
            if ca != cb:
                common = min(len(ca), len(cb))
                index = next((k for k in range(common) if ca[k] != cb[k]), common)
                return offset + index, path_a.stat().st_size, path_b.stat().st_size
            offset += len(ca)


def raw_diff(dir_a, dir_b, frames, revalidate=None):
    json_same = rgba_same = True
    first = None
    for index in range(frames):
        for ext in ("json", "rgba"):
            pa, pb = Path(dir_a) / f"{index}.{ext}", Path(dir_b) / f"{index}.{ext}"
            if not (pa.is_file() and pb.is_file()):
                return None, None, None, {"frame": index, "file": f"{index}.{ext}", "missing": True}
            found = file_diff(pa, pb)
            if found is not None:
                # Primary validation covers identical metadata and same-length pixel changes.
                if revalidate is not None and (ext == "json" or found[1] != found[2]):
                    revalidate.add(index)
                if ext == "json":
                    json_same = False
                else:
                    rgba_same = False
                if first is None:
                    first = {"frame": index, "file": f"{index}.{ext}", "offset": found[0], "size_a": found[1], "size_b": found[2]}
    return json_same, rgba_same, first, None


def complete(directory, frames):
    # Fork is denied and the child has stopped. Validate the entire tree once,
    # even for failed or partial captures used later for difference diagnostics.
    directory = Path(directory)
    if not stat.S_ISDIR(directory.parent.lstat().st_mode):
        raise ValueError("unsafe capture invocation")
    try:
        mode = directory.lstat().st_mode
    except FileNotFoundError:
        return False
    if not stat.S_ISDIR(mode):
        raise ValueError("unsafe capture directory")
    want = {f"{i}.{e}" for i in range(frames) for e in ("json", "rgba")}
    extra = False
    with os.scandir(directory) as entries:
        for entry in entries:
            info = entry.stat(follow_symlinks=False)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise ValueError(f"unsafe capture file: {entry.name!r}")
            if entry.name not in want:
                extra = True
            else:
                want.remove(entry.name)
    return not want and not extra


def preserve_frame(pair_dir, tag, source_dir, frame):
    copied = []
    for ext in ("json", "rgba"):
        source = Path(source_dir) / f"{frame}.{ext}"
        try:
            info = os.lstat(source)
        except OSError:
            continue
        if not stat.S_ISREG(info.st_mode) or info.st_size > PAIR_LIMIT:
            continue
        pair_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(pair_dir, 0o700)
        target = pair_dir / f"{tag}.{frame}.{ext}"
        shutil.copyfile(source, target)
        os.chmod(target, 0o600)
        copied.append(str(target))
    return copied


def quote(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def build_profile(exe, workdir, invocation):
    exe, workdir, invocation = map(lambda p: os.path.realpath(str(p)), (exe, workdir, invocation))
    deny_paths = []
    for path in ("/Users", pwd.getpwuid(os.getuid()).pw_dir, "/Volumes", "/private/tmp", "/private/var/root", "/Library/Keychains", "/Network"):
        resolved = os.path.realpath(path)
        if resolved not in deny_paths:
            deny_paths.append(resolved)
    deny_reads = "\n".join(f"(deny file-read* (subpath {quote(p)}))" for p in deny_paths)
    deny_mach = "\n".join(f"(deny mach-lookup (global-name {quote(s)}))" for s in ("com.apple.coreservices.launchservicesd", "com.apple.securityd", "com.apple.SecurityServer", "com.apple.trustd"))
    exe_dir = os.path.dirname(exe)
    extra = [os.path.dirname(exe_dir)] if os.path.basename(exe_dir) == "MacOS" and os.path.basename(os.path.dirname(exe_dir)) == "Contents" else []
    extra_reads = "\n".join(f"(allow file-read* (subpath {quote(p)}))" for p in extra)
    return SBPL_TEMPLATE.format(invocation=quote(invocation), inputs=quote(os.path.join(workdir, "inputs")), schedule=quote(os.path.join(workdir, "schedule.json")), exe=quote(exe), exe_dir=quote(exe_dir), extra_reads=extra_reads, deny_reads=deny_reads, deny_mach=deny_mach)


CHILD_INTERRUPTS = (signal.SIGINT, signal.SIGTERM, signal.SIGQUIT, signal.SIGHUP)


def child_limits():
    signal.pthread_sigmask(signal.SIG_UNBLOCK, CHILD_INTERRUPTS)
    resource.setrlimit(resource.RLIMIT_FSIZE, (FILE_LIMIT, FILE_LIMIT))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


def child_environment(invocation):
    home, tmp, config, cache, data = (invocation / n for n in ("home", "tmp", "config", "cache", "data"))
    for directory in (home, tmp, config, cache, data, invocation / "cwd"):
        directory.mkdir(parents=True, exist_ok=True)
        os.chmod(directory, 0o700)
    proxy = "http://127.0.0.1:9"
    return {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp) + "/", "TMP": str(tmp), "TEMP": str(tmp), "XDG_CONFIG_HOME": str(config), "XDG_CACHE_HOME": str(cache), "XDG_DATA_HOME": str(data), "USER": "parity", "LOGNAME": "parity", "SHELL": "/bin/sh", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "TZ": "UTC", "TERM": "dumb", "http_proxy": proxy, "https_proxy": proxy, "HTTP_PROXY": proxy, "HTTPS_PROXY": proxy, "all_proxy": proxy, "ALL_PROXY": proxy, "NO_PROXY": "localhost,127.0.0.1", "no_proxy": "localhost,127.0.0.1"}


def ps_identity(pid):
    try:
        result = subprocess.run(["/bin/ps", "-o", "pid=,uid=,ppid=,pgid=,sess=,lstart=", "-p", str(pid)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"error": str(exc)}
    text = result.stdout.decode("utf-8", "replace").strip()
    if result.returncode != 0 or not text:
        return {"error": result.stderr.decode("utf-8", "replace").strip() or "ps-failed"}
    parts = text.split(None, 5)
    if len(parts) != 6:
        return {"error": f"ps-unparsed: {text}"}
    try:
        session = int(parts[4])
        return {"pid": int(parts[0]), "uid": int(parts[1]), "ppid": int(parts[2]), "pgid": int(parts[3]), "sess": session, "sid": session, "birth": parts[5].strip()}
    except ValueError as exc:
        return {"error": f"ps-unparsed: {exc}"}


def still_owned(proc, ident):
    if not ident or ident.get("error"):
        return False
    current = ps_identity(proc.pid)
    if current.get("error") or current.get("uid") != os.getuid():
        return False
    return all(current.get(k) == ident.get(k) for k in ("pid", "uid", "ppid", "pgid", "sess", "sid", "birth"))


def stop_owned(proc, ident, identity_ok):
    if proc.poll() is not None:
        return {"stopped": True, "ambiguous": False}
    if not identity_ok or not still_owned(proc, ident):
        return {"stopped": False, "ambiguous": True}
    proc.terminate()
    try:
        proc.wait(timeout=2)
        return {"stopped": True, "ambiguous": False}
    except subprocess.TimeoutExpired:
        pass
    if not still_owned(proc, ident):
        return {"stopped": False, "ambiguous": True}
    proc.kill()
    try:
        proc.wait(timeout=5)
        return {"stopped": True, "ambiguous": False}
    except subprocess.TimeoutExpired:
        return {"stopped": False, "ambiguous": True}


def run_child(exe, input_path, schedule_path, workdir, invocation, timeout, srgb=False, seed=None, composited=False):
    output_dir = invocation / "out"
    profile = invocation / "sandbox.sb"
    profile_text = build_profile(exe, workdir, invocation)
    profile.write_text(profile_text, encoding="utf-8")
    os.chmod(profile, 0o600)
    environment = child_environment(invocation)
    if seed is not None:
        environment["TANGO_PARITY_SEED"] = str(seed)
    stdout_path, stderr_path = invocation / "stdout.txt", invocation / "stderr.txt"
    command = ["/usr/bin/sandbox-exec", "-f", str(profile), str(exe), str(input_path), str(schedule_path), str(output_dir)]
    if srgb:
        command.append("--srgb")
    if composited:
        command.append("--composited")
    result = {"output_dir": str(output_dir), "sandbox_profile": profile_text, "identity": None, "error": None, "timed_out": False, "stderr": "", "ambiguous": False}
    proc = ident = None
    identity_ok = False
    pending = None
    waiting = False

    def interrupt(signum, frame):
        nonlocal pending
        # Only break the ordinary wait. Registration and both cleanup paths must
        # finish even if another interrupt arrives during ownership checks.
        if pending is None:
            pending = KeyboardInterrupt() if signum == signal.SIGINT else SystemExit(128 + signum)
            if waiting:
                raise pending

    with open(stdout_path, "wb") as stdout_handle, open(stderr_path, "w+b") as stderr_handle:
        handlers = {}
        previous = signal.pthread_sigmask(signal.SIG_BLOCK, CHILD_INTERRUPTS)
        try:
            for signum in CHILD_INTERRUPTS:
                handlers[signum] = signal.signal(signum, interrupt)
            try:
                proc = subprocess.Popen(command, cwd=str(invocation / "cwd"), env=environment, stdin=subprocess.DEVNULL, stdout=stdout_handle, stderr=stderr_handle, start_new_session=True, preexec_fn=child_limits)
            except OSError as exc:
                result["error"] = f"spawn-failed: {exc}"
                return result
            ident = ps_identity(proc.pid)
            expected = {"pid": proc.pid, "uid": os.getuid(), "ppid": os.getpid(), "pgid": proc.pid}
            identity_ok = (not ident.get("error") and bool(ident.get("birth")) and ident.get("sid") in (0, proc.pid) and all(ident.get(k) == v for k, v in expected.items()))
            result["identity"] = ident
            if not identity_ok:
                result["ambiguous"] = True
                result["error"] = "ambiguous-identity"
            signal.pthread_sigmask(signal.SIG_SETMASK, previous)
            try:
                try:
                    waiting = True
                    if pending is not None:
                        raise pending
                    returncode = proc.wait(timeout=timeout)
                finally:
                    waiting = False
            except subprocess.TimeoutExpired:
                result["timed_out"] = True
                stop = stop_owned(proc, ident, identity_ok)
                if stop["ambiguous"] or not stop["stopped"]:
                    result["ambiguous"] = True
                    result["error"] = result["error"] or "ambiguous-process"
                else:
                    result["error"] = result["error"] or f"timeout after {timeout}s"
                returncode = proc.poll()
            result["returncode"] = returncode
            if result["error"] is None and returncode != 0:
                result["error"] = f"exit-{returncode}"
        except BaseException:
            if proc is not None:
                stop = stop_owned(proc, ident, identity_ok)
                if not identity_ok or stop["ambiguous"] or not stop["stopped"]:
                    raise AmbiguousChild(f"child {proc.pid} could not be confirmed stopped after interrupt") from None
            raise
        finally:
            for signum, handler in handlers.items():
                signal.signal(signum, handler)
            signal.pthread_sigmask(signal.SIG_SETMASK, previous)
        if pending is not None:
            if result["ambiguous"]:
                raise AmbiguousChild(f"child {proc.pid}: {result['error']}")
            raise pending
        if not result["ambiguous"]:
            result["stderr"] = tail_bytes(stderr_handle)
    return result


def remove_workdir(path, token):
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        return True, None
    except OSError as exc:
        return False, f"cleanup-lstat: {exc}"
    if not stat.S_ISDIR(info.st_mode):
        return False, "cleanup: workdir is not a real directory"
    marker = path / ".owner"
    try:
        marker_info = os.lstat(marker)
        if not stat.S_ISREG(marker_info.st_mode) or marker.read_text("utf-8") != token:
            return False, "cleanup: workdir owner marker mismatch"
    except OSError as exc:
        return False, f"cleanup-marker: {exc}"
    try:
        shutil.rmtree(path)
    except OSError as exc:
        return False, f"cleanup-failed: {exc}"
    return True, None


def record_capture(connection, case_id, label, result, frames, is_complete):
    with connection:
        connection.execute(
            "INSERT INTO invocations VALUES (?, ?, ?, ?, ?, ?)",
            (case_id, label, result["sandbox_profile"], result.get("returncode"),
             result["stderr"], result["error"]),
        )
        output = Path(result["output_dir"])
        if result["error"] or not is_complete:
            return
        for frame in range(frames):
            metadata = (output / f"{frame}.json").read_text()
            pixels = (output / f"{frame}.rgba").read_bytes()
            digest = sha256_bytes(pixels)
            if not connection.execute("SELECT 1 FROM images WHERE sha256 = ?", (digest,)).fetchone():
                connection.execute("INSERT INTO images VALUES (?, ?)", (digest, zlib.compress(pixels, 1)))
            connection.execute("INSERT INTO captures VALUES (?, ?, ?, ?, ?)",
                               (case_id, label, frame, metadata, digest))


def audit_case(connection, case_id, frames):
    """Fail-closed evidence check: exactly the four invocations, none failed, every frame captured."""
    problems = []
    rows = {side: error if error is not None or code == 0 else f"exit-{code}"
            for side, code, error in connection.execute("SELECT side, exit_code, error FROM invocations WHERE case_id = ?", (case_id,))}
    missing = [label for label in CAPTURE_LABELS if label not in rows]
    extra = sorted(set(rows) - set(CAPTURE_LABELS))
    if missing:
        problems.append(f"missing-invocation: {','.join(missing)}")
    if extra:
        problems.append(f"extra-invocation: {','.join(extra)}")
    for label in CAPTURE_LABELS:
        if label in rows and rows[label] is not None:
            problems.append(f"failed-invocation: {label}-{rows[label]}")
    captured = {}
    for side, frame in connection.execute("SELECT side, frame FROM captures WHERE case_id = ?", (case_id,)):
        captured.setdefault(side, set()).add(frame)
    want = set(range(frames))
    for side in CAPTURE_LABELS:
        if captured.get(side) != want:
            problems.append(f"capture-frames: {side} has {len(captured.get(side, ()))} of {frames}")
    problems.extend(f"extra-capture: {side}" for side in sorted(captured.keys() - set(CAPTURE_LABELS)))
    return problems


def repeat_diff(first_dir, second_dir, frames, pair_dir, tags, revalidate):
    """Byte-compare two captures of one side; preserve the first differing frame pair."""
    json_same, rgba_same, first, missing = raw_diff(first_dir, second_dir, frames, revalidate)
    if missing is not None:
        return None, missing
    found = {"json_repeatable": int(json_same), "rgba_repeatable": int(rgba_same), "repeatable": int(json_same and rgba_same)}
    if first is not None:
        found["repeat_first_frame"] = first["frame"]
        found["repeat_detail"] = json.dumps(first, sort_keys=True)
        copied = preserve_frame(pair_dir, tags[0], first_dir, first["frame"])
        copied += preserve_frame(pair_dir, tags[1], second_dir, first["frame"])
        if copied:
            found["repeat_pair_dir"] = str(pair_dir)
    return found, None


def compare_metrics(connection, case_id):
    return connection.execute(
        "SELECT status, first_mismatch_frame, first_mismatch, error FROM cases WHERE case_id = ?",
        (case_id,),
    ).fetchone()


def insert_row(connection, table, row):
    keys = list(row.keys())
    connection.execute(f"INSERT OR REPLACE INTO {table} ({','.join(keys)}) VALUES ({','.join('?' for _ in keys)})", [row[key] for key in keys])
    connection.commit()


def corpus_schedule(rows):
    # Frame zero is the opening. Keep another half-second after release for momentum.
    by_tick = {}
    last = 0
    for tick, events in rows:
        if type(tick) is not int or not last < tick <= 600 or not isinstance(events, list) or not events:
            raise ValueError(f"invalid input at tick {tick!r}")
        by_tick[tick] = events
        last = tick
    return [{"dt": 1 / 60, "events": by_tick.get(tick, [])} for tick in range(last + 31)]


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("examples", help="directory holding the original .origami documents")
    parser.add_argument("reference", help="reference capture executable")
    parser.add_argument("tango", help="Tango capture executable")
    parser.add_argument("destination", help="new or empty evidence destination directory")
    parser.add_argument("--case", action="append", default=[], help="case stem(s), comma separated; repeatable")
    parser.add_argument("--case-file", action="append", default=[], help="file listing case stems; repeatable")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--trace", action="append", default=[], help="trace name(s); default opening")
    mode.add_argument("--schedule", help="arbitrary schedule JSON path")
    mode.add_argument("--corpus", action="store_true", help="replay synthetic per-document physical inputs from inputs.json")
    parser.add_argument("--origami", action="append", default=[], help="alternate .origami file/dir for held-out")
    parser.add_argument("--expect-count", type=int, default=69, help="expected originals (0 disables)")
    parser.add_argument("--timeout", type=float, default=120.0, help="seconds per capture invocation")
    parser.add_argument("--srgb", action="store_true", help="use sRGB color profile in both capture CLIs")
    parser.add_argument("--composited", action="store_true", help="render both live layer trees with the Metal compositor instead of bitmap snapshots")
    parser.add_argument("--seed", type=int, help="instrument both Random patches with the same uint32 seed")
    args = parser.parse_args(argv)
    if args.seed is not None and not 0 <= args.seed <= 0xffffffff:
        parser.error("--seed must be an unsigned 32-bit integer")
    return args


def main(argv=None):
    os.umask(0o077)
    args = parse_args(argv)
    destination = Path(args.destination).expanduser().resolve()
    if destination.exists():
        if not destination.is_dir() or any(destination.iterdir()):
            print(f"error: destination must be new or empty: {destination}", file=sys.stderr)
            return 2
    else:
        destination.mkdir(parents=True, exist_ok=True)
    os.chmod(destination, 0o700)
    db_path = destination / "evidence.sqlite3"
    try:
        descriptor = os.open(db_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except FileExistsError:
        print(f"error: evidence database already exists: {db_path}", file=sys.stderr)
        return 2
    os.close(descriptor)
    connection = sqlite3.connect(str(db_path), timeout=30.0)
    connection.execute("PRAGMA journal_mode=DELETE")
    connection.execute("PRAGMA synchronous=FULL")
    connection.executescript(SCHEMA)
    connection.commit()
    run_id = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) + "-" + secrets.token_hex(4)
    run_row = {"run_id": run_id, "started_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "examples_dir": str(args.examples), "reference_exe": str(args.reference), "tango_exe": str(args.tango), "color_mode": "srgb" if args.srgb else "default", "sandbox_profile": SBPL_TEMPLATE, "expect_count": args.expect_count, "status": "running", "notes": LIMITATIONS}
    run_row["random_seed"] = args.seed
    run_row["capture_mode"] = "composited" if args.composited else "snapshot"

    def fatal(message):
        run_row.update(status="blocked", exit_code=2, finished_at=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), notes=f"{message}\n{LIMITATIONS}")
        insert_row(connection, "orchestrator_runs", run_row)
        print(f"blocked: {message}", file=sys.stderr)
        return 2

    try:
        if not Path("/usr/bin/sandbox-exec").exists():
            return fatal("sandbox-exec is unavailable; refusing to run unsandboxed")
        if args.timeout <= 0 or not math.isfinite(args.timeout):
            return fatal("timeout must be a positive number")
        reference_exe = Path(args.reference).expanduser().resolve()
        tango_exe = Path(args.tango).expanduser().resolve()
        for label, candidate, raw in (("reference", reference_exe, args.reference), ("tango", tango_exe, args.tango)):
            if not candidate.is_file() or not os.access(candidate, os.X_OK):
                return fatal(f"{label} executable is missing or not executable: {raw}")
        run_row.update(reference_exe=str(reference_exe), tango_exe=str(tango_exe), reference_sha256=sha256_file(reference_exe), tango_sha256=sha256_file(tango_exe))
        if run_row["reference_sha256"] == run_row["tango_sha256"]:
            return fatal("the two capture binaries must be different")
        sys.path.insert(0, str(SCRIPT_DIR))
        try:
            from compare import compare as compare_fn, read_schedule, validate_repeat
        except Exception as exc:
            return fatal(f"cannot import adjacent compare.py: {type(exc).__name__}: {exc}")
        trace_file = "inputs.json" if args.corpus else "traces.json"
        try:
            traces_bytes = (SCRIPT_DIR / trace_file).read_bytes()
            traces = json.loads(traces_bytes)
            if not isinstance(traces, dict):
                raise ValueError("expected an object of named traces")
        except (OSError, ValueError) as exc:
            return fatal(f"cannot load {trace_file}: {exc}")
        run_row["traces_sha256"] = sha256_bytes(traces_bytes)
        schedules = []
        if args.corpus:
            run_row["schedule_source"] = "inputs.json:synthetic"
        elif args.schedule:
            schedule_file = Path(args.schedule).expanduser().resolve()
            try:
                raw = schedule_file.read_bytes()
                schedule = json.loads(raw)
            except Exception as exc:
                return fatal(f"cannot read supplied schedule: {exc}")
            if not isinstance(schedule, list) or not schedule:
                return fatal("supplied schedule must be a non-empty array of frames")
            schedules.append(("schedule", schedule, raw))
            run_row["schedule_source"] = f"schedule:{schedule_file}"
        else:
            names = []
            for item in args.trace:
                names.extend(part.strip() for part in item.split(",") if part.strip())
            names = list(dict.fromkeys(names or ["opening"]))
            for name in names:
                if name not in traces:
                    return fatal(f"unknown trace {name!r}; available: {', '.join(sorted(traces))}")
                schedule = traces[name]
                if not isinstance(schedule, list) or not schedule:
                    return fatal(f"trace {name!r} must be a non-empty array of frames")
                schedules.append((name, schedule, json.dumps(schedule, separators=(",", ":")).encode()))
            run_row["schedule_source"] = "traces:" + ",".join(names)
        case_stems = []
        for item in args.case:
            case_stems.extend(part.strip() for part in item.split(",") if part.strip())
        for case_file in args.case_file:
            try:
                text = Path(case_file).read_text("utf-8")
            except OSError as exc:
                return fatal(f"cannot read case file {case_file}: {exc}")
            try:
                loaded = json.loads(text)
            except ValueError:
                case_stems.extend(part for part in re.split(r"[\s,]+", text) if part)
            else:
                if isinstance(loaded, list):
                    case_stems.extend(str(item).strip() for item in loaded if str(item).strip())
                elif isinstance(loaded, str) and loaded.strip():
                    case_stems.append(loaded.strip())
                else:
                    return fatal(f"case file must hold stems: {case_file}")
        case_stems = list(dict.fromkeys(case_stems))
        if args.origami:
            documents = []
            for path in args.origami:
                candidate = Path(path).expanduser()
                if candidate.is_dir():
                    documents.extend(sorted(candidate.rglob("*.origami")))
                elif candidate.is_file() and candidate.suffix.lower() == ".origami":
                    documents.append(candidate)
                else:
                    return fatal(f"alternate origami is missing or not .origami: {candidate}")
        else:
            examples = Path(args.examples)
            if not examples.is_dir():
                return fatal(f"examples directory is missing: {examples}")
            documents = sorted(examples.rglob("*.origami"))
        by_stem = {}
        for document in sorted(documents, key=lambda path: path.stem):
            if document.stem in by_stem:
                return fatal(f"duplicate document stem {document.stem!r}")
            by_stem[document.stem] = document
        run_row["discovered_count"] = len(by_stem)
        if case_stems:
            missing = [stem for stem in case_stems if stem not in by_stem]
            if missing:
                return fatal(f"unknown case stem(s): {', '.join(missing)}")
            documents = [by_stem[stem] for stem in case_stems]
        else:
            documents = [by_stem[stem] for stem in sorted(by_stem)]
        if not documents:
            return fatal("no .origami documents selected")
        if not args.origami and not case_stems and args.expect_count and len(by_stem) != args.expect_count:
            return fatal(f"expected {args.expect_count} originals in {args.examples}, found {len(by_stem)}")
        schedules_dir, diff_root, work_root = destination / "schedules", destination / "first-diff", destination / ".work"
        for directory in (schedules_dir, diff_root, work_root):
            directory.mkdir(parents=True, exist_ok=True)
            os.chmod(directory, 0o700)
        summary = dict.fromkeys(("pass", "mismatch", "nonrepeatable", "unavailable", "blocked"), 0)
        any_failure = any_blocked = False
        abort_run = False
        if args.corpus:
            expected_cases = [document.stem for document in documents]
        else:
            expected_cases = [document.stem if len(schedules) == 1 else f"{document.stem}::{name}"
                              for document in documents for name, _, _ in schedules]
        for document in documents:
            if abort_run:
                break
            stem = document.stem
            if args.corpus:
                try:
                    schedule = corpus_schedule(traces[stem])
                except (KeyError, TypeError, ValueError) as exc:
                    return fatal(f"invalid or missing input for {stem}: {exc}")
                schedules = [("corpus", schedule, json.dumps(schedule, separators=(",", ":")).encode())]
            source = document.resolve()
            preview = source.parent / f".{stem}.png"
            input_row = {"run_id": run_id, "stem": stem, "source_path": str(source), "origami_sha256": None, "origami_bytes": None, "preview_path": None, "preview_sha256": None, "preview_bytes": None}
            input_error = None
            if not source.is_file():
                input_error = f"input-missing: {source}"
            elif source.stat().st_size > INPUT_LIMIT:
                input_error = f"input-too-large: {source.stat().st_size}"
            else:
                input_row.update(origami_bytes=source.stat().st_size, origami_sha256=sha256_file(source))
            preview_ok = input_error is None and preview.is_file() and not preview.is_symlink() and preview.stat().st_size <= PREVIEW_LIMIT
            if preview_ok:
                input_row.update(preview_path=str(preview), preview_bytes=preview.stat().st_size, preview_sha256=sha256_file(preview))
            insert_row(connection, "orchestrator_inputs", input_row)
            for trace_name, schedule, schedule_bytes in schedules:
                case_id = stem if len(schedules) == 1 else f"{stem}::{trace_name}"
                safe = safe_name(case_id)
                schedule_path = schedules_dir / f"{safe}.json"
                workdir = work_root / f"{run_id}-{safe}"
                token = f"{run_id}:{safe}:{secrets.token_hex(8)}"
                row = {"run_id": run_id, "case_id": case_id, "stem": stem, "trace": trace_name, "schedule_path": str(schedule_path), "schedule_sha256": sha256_bytes(schedule_bytes), "frame_count": len(schedule), "origami_sha256": input_row["origami_sha256"], "parity": 0, "status": "blocked"}
                blocked, failed = [], []
                retain = False
                try:
                    workdir.mkdir(parents=True, exist_ok=False)
                    os.chmod(workdir, 0o700)
                    (workdir / ".owner").write_text(token, encoding="utf-8")
                    os.chmod(workdir / ".owner", 0o600)
                    schedule_path.write_bytes(schedule_bytes)
                    os.chmod(schedule_path, 0o600)
                    normalized = read_schedule(schedule_path)
                    inputs = workdir / "inputs"
                    inputs.mkdir()
                    os.chmod(inputs, 0o700)
                    if input_error:
                        blocked.append(input_error)
                        raise RuntimeError(input_error)
                    staged = inputs / source.name
                    copy_verified(source, staged, input_row["origami_sha256"])
                    if preview_ok:
                        copy_verified(preview, inputs / f".{stem}.png", input_row["preview_sha256"])
                    staged_schedule = workdir / "schedule.json"
                    staged_schedule.write_bytes(schedule_bytes)
                    os.chmod(staged_schedule, 0o600)
                    results = {}
                    frames = len(schedule)
                    for label in CAPTURE_LABELS:
                        executable = reference_exe if label.startswith("ref") else tango_exe
                        invocation = workdir / "inv" / label
                        invocation.mkdir(parents=True, exist_ok=True)
                        os.chmod(invocation, 0o700)
                        results[label] = run_child(executable, staged, staged_schedule, workdir, invocation,
                                                   args.timeout, args.srgb, args.seed, args.composited)
                        identity = results[label]["identity"]
                        row[f"{label}_identity"] = json.dumps(identity, sort_keys=True) if identity is not None else None
                        if results[label]["ambiguous"]:
                            raise AmbiguousChild(f"{label}: {results[label]['error']}")
                        is_complete = complete(results[label]["output_dir"], frames)
                        record_capture(connection, case_id, label, results[label], frames, is_complete)
                        if results[label]["error"]:
                            blocked.append(f"{label}-{results[label]['error']}")
                        elif not is_complete:
                            blocked.append(f"{label}-incomplete-capture")
                    blocked.extend(audit_case(connection, case_id, frames))
                    ref1, ref2, tango_run, tango2 = (results[label] for label in CAPTURE_LABELS)
                    extra_ref = ("\n--ref2--\n" + ref2["stderr"]) if ref2["stderr"] and ref2["stderr"] != ref1["stderr"] else ""
                    row["ref_stderr"] = (ref1["stderr"] + extra_ref)[-2 * STDERR_LIMIT:]
                    extra_tango = ("\n--tango2--\n" + tango2["stderr"]) if tango2["stderr"] and tango2["stderr"] != tango_run["stderr"] else ""
                    row["tango_stderr"] = (tango_run["stderr"] + extra_tango)[-2 * STDERR_LIMIT:]
                    unstable = []
                    for side, prefix, first_label, second_label in REPEAT_SIDES:
                        revalidate = set()
                        second_dir = results[second_label]["output_dir"]
                        found, missing = repeat_diff(results[first_label]["output_dir"], second_dir, frames,
                                                     diff_root / safe, (f"repeat_{first_label}", f"repeat_{second_label}"), revalidate)
                        if missing is not None:
                            blocked.append(f"{side}-missing-capture: {json.dumps(missing, sort_keys=True)}")
                            continue
                        row.update({prefix + key: value for key, value in found.items()})
                        for index in sorted(revalidate):
                            try:
                                validate_repeat(second_dir, index, normalized[index], second_label)
                            except (OSError, ValueError) as exc:
                                blocked.append(f"{second_label}-invalid-capture: frame {index}: {exc}")
                                break
                        else:
                            if not found["repeatable"]:
                                unstable.append(side)
                                failed.append(f"{side}-not-repeatable")
                    row["nonrepeatable_side"] = ",".join(unstable) or None
                    connection.commit()
                    verdict = None
                    try:
                        verdict = compare_fn(str(schedule_path), ref1["output_dir"], tango_run["output_dir"], str(db_path), case_id)
                    except Exception as exc:
                        row["parity_error"] = f"{type(exc).__name__}: {exc}"
                        raise RuntimeError(f"compare-error: {row['parity_error']}") from exc
                    metrics = compare_metrics(connection, case_id)
                    if metrics:
                        row["parity_status"] = metrics[0]
                        if metrics[1] is not None:
                            row["parity_first_frame"] = int(metrics[1])
                        row["parity_detail"] = metrics[2] or metrics[3]
                    if verdict is True:
                        if metrics and metrics[0] == "exact" and not blocked:
                            # Either side unstable means the pairing is unobservable, never parity.
                            row["parity"] = int(bool(row.get("repeatable")) and bool(row.get("tango_repeatable")))
                        else:
                            row["parity"] = 0
                            blocked.append("parity-unobserved")
                    elif verdict is False:
                        row["parity"] = 0
                        if metrics and metrics[0] in ("different", "unavailable"):
                            failed.append(metrics[0])
                        elif not metrics:
                            blocked.append("missing comparison metrics")
                        else:
                            blocked.append(f"invalid-comparison: {metrics[0]}: {row.get('parity_detail')}")
                    else:
                        row["parity"] = 0
                        row["parity_error"] = f"non-boolean result {type(verdict).__name__}"
                        blocked.append(f"compare-error: {row['parity_error']}")
                    if row["parity"] == 0:
                        first_frame = row.get("parity_first_frame")
                        if first_frame is None:
                            _, _, raw_first, raw_missing = raw_diff(ref1["output_dir"], tango_run["output_dir"], frames)
                            if raw_first is not None:
                                first_frame = raw_first["frame"]
                                row["parity_detail"] = row.get("parity_detail") or json.dumps(raw_first, sort_keys=True)
                            elif raw_missing is not None:
                                first_frame = raw_missing["frame"]
                        if first_frame is not None:
                            row["parity_first_frame"] = int(first_frame)
                            pair_dir = diff_root / safe
                            copied = preserve_frame(pair_dir, "ref", ref1["output_dir"], int(first_frame))
                            copied += preserve_frame(pair_dir, "tango", tango_run["output_dir"], int(first_frame))
                            if copied:
                                row["parity_pair_dir"] = str(pair_dir)
                except AmbiguousChild as exc:
                    retain = True
                    abort_run = True
                    blocked.append(f"ambiguous-child: {exc}")
                except Exception as exc:
                    blocked.append(f"orchestration-error: {type(exc).__name__}: {exc}")
                finally:
                    if retain:
                        row["workdir"] = str(workdir)
                        blocked.append("workdir-retained")
                    else:
                        cleaned, reason = remove_workdir(workdir, token)
                        if not cleaned:
                            row["workdir"] = str(workdir)
                            abort_run = True
                            blocked.append(reason)
                row["blocked_reason"] = "; ".join(dict.fromkeys(blocked)) or None
                row["failure_reason"] = "; ".join(dict.fromkeys(failed)) or None
                if blocked:
                    row["status"] = "blocked"
                    row["parity"] = 0
                    any_blocked = True
                elif not row.get("repeatable") or not row.get("tango_repeatable"):
                    row["status"] = "nonrepeatable"
                elif row.get("parity_status") == "unavailable":
                    row["status"] = "unavailable"
                else:
                    row["status"] = "mismatch" if failed else "pass"
                if row["status"] != "pass":
                    any_failure = True
                summary[row["status"]] += 1
                insert_row(connection, "orchestrator_cases", row)
                print(f"{row['status'].upper()} {case_id} frames={len(schedule)} parity={row['parity']} repeatable={row.get('repeatable')} json_repeatable={row.get('json_repeatable')} rgba_repeatable={row.get('rgba_repeatable')}"
                      + f" tango_repeatable={row.get('tango_repeatable')} tango_json_repeatable={row.get('tango_json_repeatable')} tango_rgba_repeatable={row.get('tango_rgba_repeatable')}"
                      + (f" nonrepeatable_side={row['nonrepeatable_side']}" if row.get("nonrepeatable_side") else "")
                      + "".join(f" {key}={row[key]}" for key in ("repeat_first_frame", "tango_repeat_first_frame", "parity_first_frame") if row.get(key) is not None)
                      + (f" blocked={row['blocked_reason']}" if row["blocked_reason"] else "")
                      + (f" failed={row['failure_reason']}" if row["failure_reason"] else ""))
                if abort_run:
                    break
        try:
            work_root.rmdir()
        except OSError:
            pass
        recorded = {case for (case,) in connection.execute("SELECT case_id FROM orchestrator_cases WHERE run_id = ?", (run_id,))}
        invoked = {case for (case,) in connection.execute("SELECT DISTINCT case_id FROM invocations")}
        problems = []
        missing_cases = [case for case in expected_cases if case not in recorded]
        if missing_cases:
            problems.append(f"missing expected case(s): {', '.join(missing_cases)}")
        unexpected = sorted((recorded | invoked) - set(expected_cases))
        if unexpected:
            problems.append(f"unexpected case(s): {', '.join(unexpected)}")
        if abort_run:
            problems.append("run aborted")
        if any_blocked:
            problems.append(f"{summary['blocked']} blocked case(s)")
        exit_code = 2 if problems else 1 if any_failure else 0
        notes = "\n".join(problems + [LIMITATIONS])
        run_row.update(status={0: "passed", 1: "failed", 2: "blocked"}[exit_code], exit_code=exit_code, notes=notes, finished_at=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
        insert_row(connection, "orchestrator_runs", run_row)
        counts = " ".join(f"{name}={count}" for name, count in summary.items())
        print(f"run {run_id} trace={run_row['schedule_source']} {counts} missing={len(missing_cases)} evidence={db_path}")
        for problem in problems:
            print(f"blocked: {problem}", file=sys.stderr)
        return exit_code
    finally:
        connection.close()


if __name__ == "__main__":
    sys.exit(main())
