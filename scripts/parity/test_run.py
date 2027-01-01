"""Orchestrator gates: both capture programs run twice per case, and evidence must be complete."""
import io
import json
import os
import signal
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run as orchestrator  # noqa: E402
import verify  # noqa: E402
from test_compare import build, pixel, schedule, write  # noqa: E402

LABELS = ("ref1", "ref2", "tango", "tango2")


def change_pixel(frame):
    def hook(out, result):
        path = out / f"{frame}.rgba"
        path.write_bytes(pixel(path.read_bytes(), 2, 0, 0, (255, 0, 0, 255)))
    return hook


def change_layer(frame):
    def hook(out, result):
        path = out / f"{frame}.json"
        data = json.loads(path.read_text())
        data["layers"][0]["x"] = 0.5
        path.write_text(json.dumps(data, sort_keys=True))
    return hook


def extra_key(out, result):
    path = out / "0.json"
    data = json.loads(path.read_text())
    data["extra"] = 1
    path.write_text(json.dumps(data, sort_keys=True))


def extra_frame(out, result):
    (out / "2.json").write_text((out / "1.json").read_text())
    (out / "2.rgba").write_bytes((out / "1.rgba").read_bytes())


def drop_rgba(out, result):
    (out / "1.rgba").unlink()


def exit_three(out, result):
    result.update(error="exit-3", returncode=3, stderr="crashed")


def ambiguous(out, result):
    result.update(error="ambiguous-process", ambiguous=True, timed_out=True, returncode=None)


@unittest.skipUnless(Path("/usr/bin/sandbox-exec").exists(), "orchestrator refuses to run without sandbox-exec")
class OrchestratorTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        umask = os.umask(0o022)
        os.umask(umask)
        self.addCleanup(os.umask, umask)
        self.root = Path(temp.name)
        self.examples = self.root / "examples"
        self.examples.mkdir()
        for stem in ("a", "b"):
            (self.examples / f"{stem}.origami").write_bytes(stem.encode() * 8)
        self.exes = []
        for name in ("reference", "tango"):
            exe = self.root / name
            exe.write_text(f"#!/bin/sh\n# {name}\nexit 1\n")
            exe.chmod(0o755)
            self.exes.append(exe)
        self.frames = schedule(2)
        self.schedule = self.root / "schedule.json"
        self.schedule.write_text(json.dumps(self.frames))
        self.dest = self.root / "dest"
        self.hooks, self.calls = {}, []

    def fake_child(self, exe, input_path, schedule_path, workdir, invocation, timeout, srgb=False, seed=None, composited=False):
        label, stem = invocation.name, Path(input_path).stem
        self.assertEqual(Path(exe), self.exes[0 if label.startswith("ref") else 1].resolve())
        self.calls.append((stem, label))
        out = invocation / "out"
        write(out, build(self.frames))
        result = {"output_dir": str(out), "identity": {"pid": len(self.calls)}, "error": None, "timed_out": False,
                  "sandbox_profile": "(version 1)", "stderr": "", "ambiguous": False, "returncode": 0}
        for hook in self.hooks.get((stem, label), ()):
            hook(out, result)
        return result

    def run_main(self, *extra, child=None):
        stdout, stderr = io.StringIO(), io.StringIO()
        argv = [str(self.examples), str(self.exes[0]), str(self.exes[1]), str(self.dest),
                "--schedule", str(self.schedule), "--expect-count", "2", *extra]
        with mock.patch.object(orchestrator, "run_child", child or self.fake_child), redirect_stdout(stdout), redirect_stderr(stderr):
            code = orchestrator.main(argv)
        return code, stdout.getvalue(), stderr.getvalue()

    def query(self, sql, *params):
        connection = sqlite3.connect(str(self.dest / "evidence.sqlite3"))
        connection.row_factory = sqlite3.Row
        try:
            return [dict(row) for row in connection.execute(sql, params)]
        finally:
            connection.close()

    def case(self, case_id):
        rows = self.query("SELECT * FROM orchestrator_cases WHERE case_id = ?", case_id)
        self.assertEqual(len(rows), 1)
        return rows[0]

    def run_status(self):
        (row,) = self.query("SELECT status, exit_code, notes FROM orchestrator_runs")
        return row

    def test_identical_binaries_block_before_capture(self):
        self.exes[1].write_bytes(self.exes[0].read_bytes())
        code, _, err = self.run_main()
        self.assertEqual(code, 2)
        self.assertIn("the two capture binaries must be different", err)
        self.assertEqual(self.calls, [])
        self.assertEqual(self.run_status()["status"], "blocked")

    def test_invalid_repeat_after_valid_difference_blocks(self):
        def bad_metadata(**changes):
            def hook(out, result):
                path = out / "1.json"
                data = json.loads(path.read_text())
                data.update(changes)
                path.write_text(json.dumps(data))
            return hook

        for name, hook, reason in (
            ("empty", lambda out, result: (out / "1.rgba").write_bytes(b""), "byte length 0 != expected 16"),
            ("schema", bad_metadata(extra=1), "extra ['extra']"),
            ("timing", bad_metadata(dt=0.02), "dt 0.02 != schedule"),
            ("events", bad_metadata(events=[{"kind": "submit"}]), "events do not match schedule"),
            ("json", lambda out, result: (out / "1.json").write_text('{"x":0,"x":1}'), "duplicate key"),
        ):
            with self.subTest(name=name):
                self.dest = self.root / name
                self.hooks[("a", "ref2")] = [change_layer(0), hook]
                self.hooks[("b", "tango2")] = [change_pixel(0), hook]
                code, out, _ = self.run_main()
                self.assertEqual(code, 2, out)
                for stem, label in (("a", "ref2"), ("b", "tango2")):
                    row = self.case(stem)
                    self.assertEqual((row["status"], row["parity"], row["parity_status"]), ("blocked", 0, "exact"))
                    self.assertIn(f"{label}-invalid-capture: frame 1:", row["blocked_reason"])
                    self.assertIn(reason, row["blocked_reason"])

    def test_pass_runs_and_persists_both_repeats(self):
        code, out, _ = self.run_main()
        self.assertEqual(code, 0, out)
        self.assertEqual(self.calls, [(stem, label) for stem in ("a", "b") for label in LABELS])
        sides = self.query("SELECT case_id, side, COUNT(*) AS n FROM captures GROUP BY case_id, side ORDER BY case_id, side")
        self.assertEqual([(r["case_id"], r["side"], r["n"]) for r in sides],
                         [(stem, label, 2) for stem in ("a", "b") for label in sorted(LABELS)])
        row = self.case("a")
        self.assertEqual((row["status"], row["parity"], row["repeatable"], row["tango_repeatable"], row["tango_json_repeatable"],
                          row["tango_rgba_repeatable"], row["nonrepeatable_side"], row["tango_repeat_detail"]),
                         ("pass", 1, 1, 1, 1, 1, None, None))
        self.assertEqual(json.loads(row["tango2_identity"]), {"pid": 4})
        self.assertEqual(self.run_status()["status"], "passed")
        self.assertIn("PASS a ", out)
        self.assertIn("tango_repeatable=1", out)

    def test_tango_nonrepeatable_is_never_parity(self):
        self.hooks[("a", "tango2")] = [change_pixel(1)]
        code, out, _ = self.run_main()
        self.assertEqual(code, 1)
        row = self.case("a")
        self.assertEqual((row["status"], row["parity"], row["parity_status"], row["repeatable"], row["tango_repeatable"],
                          row["tango_json_repeatable"], row["tango_rgba_repeatable"], row["tango_repeat_first_frame"],
                          row["nonrepeatable_side"], row["failure_reason"]),
                         ("nonrepeatable", 0, "exact", 1, 0, 1, 0, 1, "tango", "tango-not-repeatable"))
        self.assertEqual(json.loads(row["tango_repeat_detail"]), {"frame": 1, "file": "1.rgba", "offset": 0, "size_a": 16, "size_b": 16})
        self.assertIsNone(row["repeat_detail"])
        pair = Path(row["tango_repeat_pair_dir"])
        self.assertEqual(sorted(p.name for p in pair.iterdir()),
                         ["repeat_tango.1.json", "repeat_tango.1.rgba", "repeat_tango2.1.json", "repeat_tango2.1.rgba"])
        self.assertNotEqual((pair / "repeat_tango.1.rgba").read_bytes(), (pair / "repeat_tango2.1.rgba").read_bytes())
        digests = {r["side"]: r["rgba_sha256"] for r in self.query("SELECT side, rgba_sha256 FROM captures WHERE case_id = 'a' AND frame = 1")}
        self.assertNotEqual(digests["tango"], digests["tango2"])
        self.assertEqual(digests["tango"], digests["ref1"])
        self.assertEqual(self.case("b")["status"], "pass")
        self.assertIn("NONREPEATABLE a ", out)
        self.assertIn("nonrepeatable_side=tango tango_repeat_first_frame=1", out)
        self.assertEqual(self.run_status()["status"], "failed")

    def test_reference_and_both_sides_nonrepeatable(self):
        self.hooks[("a", "ref2")] = [change_layer(0)]
        self.hooks[("b", "ref2")] = [change_pixel(1)]
        self.hooks[("b", "tango2")] = [change_layer(1)]
        code, out, _ = self.run_main()
        self.assertEqual(code, 1)
        a, b = self.case("a"), self.case("b")
        self.assertEqual((a["status"], a["parity"], a["repeatable"], a["json_repeatable"], a["rgba_repeatable"], a["tango_repeatable"],
                          a["repeat_first_frame"], a["nonrepeatable_side"]), ("nonrepeatable", 0, 0, 0, 1, 1, 0, "reference"))
        self.assertEqual(json.loads(a["repeat_detail"])["file"], "0.json")
        self.assertTrue((Path(a["repeat_pair_dir"]) / "repeat_ref2.0.json").is_file())
        self.assertEqual((b["status"], b["parity"], b["repeatable"], b["tango_repeatable"], b["tango_json_repeatable"],
                          b["tango_rgba_repeatable"], b["nonrepeatable_side"], b["failure_reason"]),
                         ("nonrepeatable", 0, 0, 0, 0, 1, "reference,tango", "reference-not-repeatable; tango-not-repeatable"))
        self.assertEqual(json.loads(b["tango_repeat_detail"])["file"], "1.json")
        self.assertIn("nonrepeatable_side=reference,tango", out)

    def test_checkpoint_rejects_lost_evidence_after_successful_worker(self):
        code, _, _ = self.run_main()
        self.assertEqual(code, 0)
        raw = sqlite3.connect(self.dest / "evidence.sqlite3")
        self.addCleanup(raw.close)
        report = sqlite3.connect(":memory:")
        self.addCleanup(report.close)
        report.executescript(verify.SCHEMA)
        hashes = [orchestrator.sha256_file(exe) for exe in self.exes]
        report.execute("INSERT INTO build VALUES(?,?,'default','snapshot',NULL,'test')", hashes)
        report.commit()
        task = ("worker", "original", {"a": 2, "b": 2}, [])
        for sql, reason in [
            ("DELETE FROM images", "missing image data"),
            ("DELETE FROM invocations WHERE side='tango2'", "missing invocations"),
            ("UPDATE invocations SET side='other' WHERE side='ref2'", "unexpected or failed invocation"),
            ("DELETE FROM captures WHERE case_id='b' AND frame=0 AND side='tango2'", "missing frame"),
        ]:
            with self.subTest(sql=sql):
                raw.execute(sql)
                with self.assertRaisesRegex(ValueError, reason):
                    verify.collect(report, raw, task, code)
                raw.rollback()
                report.rollback()

    def test_failed_invocation_blocks_run(self):
        self.hooks[("a", "tango2")] = [exit_three]
        code, _, err = self.run_main()
        self.assertEqual(code, 2)
        row = self.case("a")
        self.assertEqual((row["status"], row["parity"]), ("blocked", 0))
        self.assertIn("tango2-exit-3", row["blocked_reason"])
        self.assertIn("failed-invocation: tango2-exit-3", row["blocked_reason"])
        self.assertIn("crashed", row["tango_stderr"])
        invocations = {r["side"]: r["error"] for r in self.query("SELECT side, error FROM invocations WHERE case_id = 'a'")}
        self.assertEqual(invocations, {"ref1": None, "ref2": None, "tango": None, "tango2": "exit-3"})
        self.assertEqual(self.query("SELECT * FROM captures WHERE case_id = 'a' AND side = 'tango2'"), [])
        self.assertEqual(self.case("b")["status"], "pass")
        self.assertEqual(self.run_status()["status"], "blocked")
        self.assertIn("1 blocked case(s)", err)

    def test_extra_and_missing_frames_block(self):
        self.hooks[("a", "tango2")] = [extra_frame]
        self.hooks[("b", "ref2")] = [drop_rgba]
        code, _, _ = self.run_main()
        self.assertEqual(code, 2)
        a, b = self.case("a"), self.case("b")
        self.assertEqual((a["status"], b["status"]), ("blocked", "blocked"))
        self.assertIn("tango2-incomplete-capture", a["blocked_reason"])
        self.assertIn("capture-frames: tango2 has 0 of 2", a["blocked_reason"])
        self.assertIn("ref2-incomplete-capture", b["blocked_reason"])
        self.assertIn('reference-missing-capture: {"file": "1.rgba", "frame": 1, "missing": true}', b["blocked_reason"])

    def test_unsafe_outputs_block_before_capture_or_difference_reads(self):
        def replace(out, result):
            path = out if kind == "directory" else out / "1.rgba"
            target = out.parent / "original"
            path.rename(target)
            if kind == "fifo":
                os.mkfifo(path)
            elif kind == "hardlink":
                os.link(target, path)
            else:
                path.symlink_to(target)

        for kind in ("directory", "symlink", "hardlink", "fifo"):
            with self.subTest(kind=kind):
                self.dest = self.root / kind
                self.hooks[("a", "ref1")] = [replace]
                # Never open a real FIFO even if the intake check regresses.
                with mock.patch.object(orchestrator, "record_capture", side_effect=AssertionError("unsafe capture read")) as record:
                    code, _, _ = self.run_main("--case", "a")
                self.assertEqual(code, 2)
                self.assertIn("unsafe capture", self.case("a")["blocked_reason"])
                record.assert_not_called()

    def test_stderr_and_profile_use_parent_originals(self):
        decoy = self.root / "decoy"
        decoy.write_text("replacement")
        profiles = []

        def spawn(command, **kwargs):
            profile = Path(command[2])
            profiles.append(profile.read_text())
            stderr = kwargs["stderr"]
            os.write(stderr.fileno(), b"original stderr")
            for path in (profile, Path(stderr.name)):
                path.unlink()
                path.symlink_to(decoy)
            write(Path(command[-1]), build(self.frames))
            proc = mock.Mock(pid=123)
            proc.wait.return_value = 0
            return proc

        identity = {"pid": 123, "uid": os.getuid(), "ppid": os.getpid(), "pgid": 123, "sid": 123, "birth": "registered"}
        with mock.patch.object(subprocess, "Popen", side_effect=spawn), \
             mock.patch.object(orchestrator, "ps_identity", return_value=identity):
            code, out, _ = self.run_main("--case", "a", child=orchestrator.run_child)
        self.assertEqual(code, 0, out)
        rows = self.query("SELECT sandbox_profile, stderr FROM invocations ORDER BY rowid")
        self.assertEqual([row["sandbox_profile"] for row in rows], profiles)
        self.assertEqual([row["stderr"] for row in rows], ["original stderr"] * 4)

    def test_ambiguous_timeout_does_not_consume_child_files(self):
        proc = mock.Mock(pid=123)
        proc.wait.side_effect = subprocess.TimeoutExpired("capture", 1)
        proc.poll.return_value = None
        with mock.patch.object(subprocess, "Popen", return_value=proc), \
             mock.patch.object(orchestrator, "ps_identity", return_value={"error": "unknown"}), \
             mock.patch.object(orchestrator, "tail_bytes") as tail:
            code, _, _ = self.run_main(child=orchestrator.run_child)
        self.assertEqual(code, 2)
        self.assertIn("ambiguous-child", self.case("a")["blocked_reason"])
        tail.assert_not_called()
        self.assertEqual(self.query("SELECT * FROM invocations"), [])

    def interrupted_capture(self, signum, *, registering=False, ambiguous=False, timed_out=False):
        # Dispatch the installed callbacks directly; never send a signal or launch a process.
        proc = mock.Mock(pid=123)
        proc.poll.return_value = None
        identity = {"pid": proc.pid, "uid": os.getuid(), "ppid": os.getpid(), "pgid": proc.pid,
                    "sess": proc.pid, "sid": proc.pid, "birth": "registered"}
        signals = (signal.SIGINT, signal.SIGTERM, signal.SIGQUIT, signal.SIGHUP)
        original = {sig: signal.getsignal(sig) for sig in signals}
        mask = signal.pthread_sigmask(signal.SIG_BLOCK, ())

        def dispatch(sig):
            handler = signal.getsignal(sig)
            self.assertIsNot(handler, original[sig])
            handler(sig, None)

        def register(pid):
            if registering:
                dispatch(signum)
            return {"error": "unknown"} if ambiguous else identity

        def wait(timeout):
            if not proc.terminate.called:
                if timed_out:
                    raise subprocess.TimeoutExpired("capture", timeout)
                dispatch(signum)
                self.fail("capture wait continued after interrupt")
            dispatch(signum)
            dispatch(signal.SIGINT)
            return -signal.SIGTERM

        proc.wait.side_effect = wait
        with mock.patch.object(subprocess, "Popen", return_value=proc) as spawn, \
             mock.patch.object(orchestrator, "ps_identity", side_effect=register):
            if ambiguous:
                code, _, _ = self.run_main(child=orchestrator.run_child)
                self.assertEqual(code, 2)
                self.assertTrue(Path(self.case("a")["workdir"]).is_dir())
                proc.terminate.assert_not_called()
                proc.wait.assert_not_called()
            else:
                with self.assertRaises(SystemExit) as exit:
                    self.run_main(child=orchestrator.run_child)
                self.assertEqual(exit.exception.code, 128 + signum)
                proc.terminate.assert_called_once_with()
                if registering:
                    proc.wait.assert_called_once_with(timeout=2)
                else:
                    proc.wait.assert_called_with(timeout=2)
                self.assertFalse(any((self.dest / ".work").iterdir()))
            spawn.assert_called_once()
            proc.kill.assert_not_called()
        self.assertEqual({sig: signal.getsignal(sig) for sig in signals}, original)
        self.assertEqual(signal.pthread_sigmask(signal.SIG_BLOCK, ()), mask)

    def test_termination_reaps_child_and_aborts_run(self):
        for sig in (signal.SIGTERM, signal.SIGQUIT, signal.SIGHUP):
            with self.subTest(signal=sig):
                self.dest = self.root / sig.name
                self.interrupted_capture(sig)

    def test_interrupt_during_registration_waits_for_identity(self):
        self.interrupted_capture(signal.SIGQUIT, registering=True)

    def test_interrupt_during_timeout_cleanup_aborts_after_reaping(self):
        self.interrupted_capture(signal.SIGTERM, timed_out=True)

    def test_interrupt_with_ambiguous_identity_retains_workdir(self):
        self.interrupted_capture(signal.SIGTERM, registering=True, ambiguous=True)

    def test_ambiguous_child_aborts_and_reports_missing_cases(self):
        self.hooks[("a", "tango")] = [ambiguous]
        code, _, err = self.run_main()
        self.assertEqual(code, 2)
        self.assertEqual(self.calls, [("a", "ref1"), ("a", "ref2"), ("a", "tango")])
        row = self.case("a")
        self.assertEqual(row["status"], "blocked")
        self.assertIn("ambiguous-child: tango: ambiguous-process", row["blocked_reason"])
        self.assertTrue(Path(row["workdir"]).is_dir())
        self.assertEqual(self.query("SELECT * FROM orchestrator_cases WHERE case_id = 'b'"), [])
        self.assertIn("missing expected case(s): b", err)
        self.assertIn("run aborted", self.run_status()["notes"])

    def test_invalid_comparison_blocks_even_when_repeatable(self):
        self.hooks[("a", "tango")] = [extra_key]
        self.hooks[("a", "tango2")] = [extra_key]
        code, _, _ = self.run_main()
        self.assertEqual(code, 2)
        row = self.case("a")
        self.assertEqual((row["status"], row["parity"], row["parity_status"], row["tango_repeatable"]), ("blocked", 0, "invalid", 1))
        self.assertIn("invalid-comparison: invalid:", row["blocked_reason"])
        self.assertIn("extra ['extra']", row["blocked_reason"])

    def test_mismatch_preserves_parity_pair(self):
        self.hooks[("a", "tango")] = [change_pixel(1)]
        self.hooks[("a", "tango2")] = [change_pixel(1)]
        code, out, _ = self.run_main()
        self.assertEqual(code, 1)
        row = self.case("a")
        self.assertEqual((row["status"], row["parity"], row["parity_status"], row["parity_first_frame"], row["tango_repeatable"],
                          row["repeatable"], row["nonrepeatable_side"]), ("mismatch", 0, "different", 1, 1, 1, None))
        pair = Path(row["parity_pair_dir"])
        self.assertEqual(sorted(p.name for p in pair.iterdir()), ["ref.1.json", "ref.1.rgba", "tango.1.json", "tango.1.rgba"])
        self.assertIn("MISMATCH a ", out)

    def test_audit_flags_missing_extra_and_failed_invocations(self):
        connection = sqlite3.connect(":memory:")
        connection.executescript(orchestrator.SCHEMA)
        for side, error in (("ref1", None), ("ref2", None), ("tango", "exit-1"), ("tango3", None)):
            connection.execute("INSERT INTO invocations VALUES ('c', ?, '', 0, '', ?)", (side, error))
        for side in ("ref1", "ref2", "tango3"):
            for frame in range(2):
                connection.execute("INSERT INTO captures VALUES ('c', ?, ?, '{}', 'x')", (side, frame))
        connection.execute("INSERT INTO captures VALUES ('c', 'ref1', 2, '{}', 'x')")
        problems = orchestrator.audit_case(connection, "c", 2)
        self.assertEqual(problems, ["missing-invocation: tango2", "extra-invocation: tango3", "failed-invocation: tango-exit-1",
                                    "capture-frames: ref1 has 3 of 2", "capture-frames: tango has 0 of 2",
                                    "capture-frames: tango2 has 0 of 2", "extra-capture: tango3"])
        connection.close()


if __name__ == "__main__":
    unittest.main()
