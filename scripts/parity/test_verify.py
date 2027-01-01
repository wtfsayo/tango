import io
import json
import os
from contextlib import closing, redirect_stderr, redirect_stdout
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import tempfile
import unittest
from unittest import mock
import zlib

import compare
import run
from test_compare import DT0, build, fill, mark_unavailable, pixel, schedule, write
import verify


WORKERS = ('group-0', 'group-1', 'opening', 'android', 'movie')
SANDBOX = Path('/usr/bin/sandbox-exec').exists()
BINARIES = {'reference': b'#!/bin/sh\n# reference\nexit 1\n', 'tango': b'#!/bin/sh\n# tango\nexit 1\n'}


def evidence(path, name, frames=None, outputs=None):
    """Run run.py on one project, as verify.py's workers do, with stand-in captures and the real comparator.

    outputs maps a capture label to frames as test_compare.build makes them; other labels capture the schedule.
    Returns run.py's exit code, which must not be blocked."""
    frames = schedule(2) if frames is None else frames
    outputs = outputs or {}

    def child(exe, input_path, schedule_path, workdir, invocation, timeout, srgb=False, seed=None, composited=False):
        out = invocation / 'out'
        write(out, outputs.get(invocation.name) or build(frames))
        return {'output_dir': str(out), 'identity': {'pid': 1}, 'error': None, 'timed_out': False,
                'sandbox_profile': '(version 1)', 'stderr': '', 'ambiguous': False, 'returncode': 0}

    umask = os.umask(0o077)
    try:
        with tempfile.TemporaryDirectory() as inputs:
            inputs = Path(inputs)
            (inputs / 'examples').mkdir()
            (inputs / 'examples' / f'{name}.origami').write_bytes(name.encode())
            (inputs / 'schedule.json').write_text(json.dumps(frames))
            for binary, data in BINARIES.items():
                (inputs / binary).write_bytes(data)
                (inputs / binary).chmod(0o755)
            argv = [str(inputs / 'examples'), str(inputs / 'reference'), str(inputs / 'tango'), str(path.parent),
                    '--schedule', str(inputs / 'schedule.json'), '--expect-count', '1', '--srgb', '--composited', '--seed', '31']
            with mock.patch.object(run, 'run_child', child), redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                code = run.main(argv)
    finally:
        os.umask(umask)
    if code not in (0, 1):
        raise AssertionError(f'run.py blocked {name}')
    return code


def report(path, comparator='rules'):
    db = sqlite3.connect(path)
    db.executescript(verify.SCHEMA)
    db.execute("INSERT INTO build VALUES(?,?,'srgb','composited',31,?)",
               (run.sha256_bytes(BINARIES['reference']), run.sha256_bytes(BINARIES['tango']), comparator))
    return db


def set_text(side, frame, text):
    return lambda raw: raw.execute('UPDATE captures SET metadata=? WHERE side=? AND frame=?', (text, side, frame))


def edit(frame, *sides, **changes):
    """Rewrite retained metadata as valid JSON with some fields replaced."""
    def change(raw):
        for side in sides:
            text, = raw.execute('SELECT metadata FROM captures WHERE side=? AND frame=?', (side, frame)).fetchone()
            data = json.loads(text)
            data.update(changes)
            set_text(side, frame, json.dumps(data, sort_keys=True))(raw)
    return change


def moved_layer(raw):
    text, = raw.execute("SELECT metadata FROM captures WHERE side='ref1' AND frame=1").fetchone()
    layer = dict(json.loads(text)['layers'][0], x=0.5)
    edit(1, 'tango', 'tango2', layers=[layer])(raw)


@unittest.skipUnless(SANDBOX, 'run.py refuses to run without sandbox-exec')
class CollectionTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.temp = Path(folder.name)
        self.raw, self.task, self.code, self.folder = self.worker()
        self.schedule = self.folder / 'schedules' / f"{run.safe_name('card')}.json"

    def connect(self, path):
        raw = sqlite3.connect(path)
        self.addCleanup(raw.close)
        return raw

    def worker(self, name='card', frames=None, outputs=None):
        folder = self.temp / f'worker-{len(list(self.temp.iterdir()))}'
        code = evidence(folder / 'evidence.sqlite3', name, frames, outputs)
        task = ('group-0', 'original', {name: len(schedule(2) if frames is None else frames)}, [])
        return self.connect(folder / 'evidence.sqlite3'), task, code, folder

    def trial(self, change):
        """A copy of the default worker folder whose schedule was changed on disk."""
        folder = self.temp / f'trial-{len(list(self.temp.iterdir()))}'
        shutil.copytree(self.folder, folder, symlinks=True)
        change(folder / self.schedule.relative_to(self.folder))
        return self.connect(folder / 'evidence.sqlite3')

    def collect(self, raw=None, task=None, code=None):
        db = report(':memory:')
        self.addCleanup(db.close)
        verify.collect(db, raw or self.raw, task or self.task, self.code if code is None else code)
        return db

    def blocks(self, cases, raw=None, task=None, code=None):
        raw = raw or self.raw
        for change, reason in cases:
            with self.subTest(reason=reason):
                if isinstance(change, str):
                    raw.execute(change)
                else:
                    change(raw)
                with self.assertRaisesRegex(ValueError, reason):
                    self.collect(raw, task, code)
                raw.rollback()

    def digest(self, side, frame, raw=None):
        return (raw or self.raw).execute('SELECT rgba_sha256 FROM captures WHERE side=? AND frame=?', (side, frame)).fetchone()[0]

    def test_real_worker_evidence_is_collected(self):
        self.assertEqual(self.code, 0)
        db = self.collect()
        self.assertEqual(db.execute('SELECT frame,ref_stable,tango_stable,exact,pixels,worst FROM samples ORDER BY frame').fetchall(),
                         [(0, 1, 1, 1, 0, 0), (1, 1, 1, 1, 0, 0)])
        self.assertEqual(db.execute('SELECT status,frames,events,schedule FROM projects').fetchall(),
                         [('pass', 2, 0, run.sha256_file(self.schedule))])

    def test_identical_repeats_are_parsed_once(self):
        with mock.patch.object(verify, '_frame', wraps=compare._frame) as parse:
            self.collect()
        self.assertEqual(parse.call_count, 2)

    def replace_image(self, payload):
        digest = self.digest('ref1', 1)
        original, = self.raw.execute('SELECT rgba_zlib FROM images WHERE sha256=?', (digest,)).fetchone()
        return lambda raw: raw.execute('UPDATE images SET rgba_zlib=? WHERE sha256=?', (payload(original), digest))

    def test_corrupt_retained_images_block(self):
        wide = fill(3, 2)

        def resized(raw):
            raw.execute('INSERT INTO images VALUES(?,?)', (run.sha256_bytes(wide), zlib.compress(wide)))
            raw.execute("UPDATE captures SET rgba_sha256=? WHERE side='tango2' AND frame=1", (run.sha256_bytes(wide),))

        self.blocks([
            (self.replace_image(lambda data: b'\0' + data[1:]), 'corrupt image .*: Error'),
            (self.replace_image(lambda data: data[:-4]), 'corrupt image .*: truncated or trailing bytes'),
            (self.replace_image(lambda data: data + b'\0'), 'corrupt image .*: truncated or trailing bytes'),
            (self.replace_image(lambda data: zlib.compress(fill(2, 2, (9, 9, 9, 255)))), 'corrupt image .*: pixels hash to'),
            (self.replace_image(lambda data: 'text'), 'corrupt image .*: a bytes-like object is required'),
            (resized, 'card/1/tango2: byte length 24 != expected 16 for 2x2'),
        ])

    def test_orphan_images_captures_frames_and_comparisons_block(self):
        stray = fill(1, 1)
        image = self.digest('ref1', 0)
        self.blocks([
            (lambda raw: raw.execute('INSERT INTO images VALUES(?,?)', (run.sha256_bytes(stray), zlib.compress(stray))),
             f'orphan image {run.sha256_bytes(stray)}'),
            (lambda raw: raw.execute("INSERT INTO captures VALUES('card','ref1',2,'{}',?)", (image,)), 'captures outside'),
            (lambda raw: raw.execute("INSERT INTO captures VALUES('ghost','tango',0,'{}',?)", (image,)), 'captures outside'),
            (lambda raw: raw.execute("INSERT INTO captures VALUES('card','tango3',0,'{}',?)", (image,)), 'captures outside'),
            ("INSERT INTO frames(case_id,frame,status,exact) VALUES('card',2,'exact',1)", 'frame records outside'),
            ("INSERT INTO frames(case_id,frame,status,exact) VALUES('ghost',0,'exact',1)", 'frame records outside'),
            ("INSERT INTO cases(case_id,status,exact) VALUES('ghost','exact',1)", 'comparisons outside'),
            ('DELETE FROM cases', 'comparisons outside'),
            ('DELETE FROM frames WHERE frame=0', 'card: missing frame 0'),
            ('DELETE FROM frames WHERE frame=1', 'card: incomplete or inconsistent repeats'),
        ])

    def test_corrupt_retained_metadata_blocks(self):
        self.blocks([
            (edit(0, 'ref2', extra=1), re.escape("card/0/ref2: invalid metadata: frame: extra ['extra']")),
            (set_text('tango', 1, '{"width": 2, "width": 2}'), "card/1/tango: invalid metadata: duplicate key 'width'"),
            (set_text('tango2', 0, '{"width": NaN}'), 'card/0/tango2: invalid metadata: non-finite JSON constant NaN'),
            (set_text('ref1', 1, '{"width": 2'), 'card/1/ref1: invalid metadata'),
            (set_text('ref1', 0, b'{}'), 'card/0/ref1: metadata is not text'),
            (edit(1, 'tango2', width=3), 'card/1/tango2: byte length 16 != expected 24 for 3x2'),
            (edit(0, 'tango', events=[{'kind': 'submit'}]), 'card/0: tango events do not match schedule'),
            # Valid metadata the comparison never saw, in both Tango repeats.
            (edit(1, 'tango', 'tango2', layers=[]), 'card/1: frame metrics do not match'),
            (moved_layer, re.escape("card/1: frame status 'exact' does not match the retained captures (different)")),
        ])

    def test_corrupt_comparison_records_block(self):
        self.blocks([
            ('UPDATE frames SET exact=0 WHERE frame=1', "card/1: frame status 'exact' does not match"),
            ("UPDATE frames SET status='different',exact=0 WHERE frame=1", "card/1: frame status 'different' does not match"),
            ("UPDATE frames SET status='invalid',exact=0 WHERE frame=0", "card/0: frame status 'invalid' does not match"),
            ("UPDATE frames SET status='unavailable',exact=0 WHERE frame=0", "card/0: frame status 'unavailable' does not match"),
            ("UPDATE frames SET status='unavailable',exact=0,unavailable=1 WHERE frame=0", 'card/0: frame metrics do not match'),
            ('UPDATE frames SET pixel_mismatch_count=NULL WHERE frame=1', 'card/1: pixel metrics do not match'),
            ('UPDATE frames SET worst_error=NULL WHERE frame=0', 'card/0: pixel metrics do not match'),
            ('UPDATE frames SET pixels_equal=0,pixel_mismatch_count=1,worst_error=1 WHERE frame=1', 'card/1: pixel metrics'),
            ('UPDATE frames SET bytes_tango=12 WHERE frame=1', 'card/1: frame metrics do not match'),
            ('UPDATE frames SET dt_reference=0.02 WHERE frame=1', 'card/1: frame metrics'),
            ('UPDATE frames SET tango_present=0 WHERE frame=0', 'card/0: frame metrics'),
            ("UPDATE frames SET error='late' WHERE frame=0", 'card/0: frame metrics'),
            ("UPDATE cases SET status='unavailable',exact=0", 'card: comparison record does not match'),
            ('UPDATE cases SET pixel_mismatch_frames=1', 'card: comparison record'),
            ('UPDATE cases SET frames_compared=1', 'card: comparison record'),
            ('UPDATE cases SET repeatability=1', 'card: comparison record'),
            ("UPDATE cases SET reference_dir=replace(reference_dir,'/ref1/','/ref2/')", 'card: inconsistent provenance'),
            ("UPDATE cases SET tango_dir=replace(tango_dir,'/tango/','/tango2/')", 'card: inconsistent provenance'),
            ("UPDATE cases SET schedule=schedule || '.old'", 'card: inconsistent provenance'),
            ("UPDATE orchestrator_cases SET schedule_path='/elsewhere/card.json'", 'card: inconsistent provenance'),
            ("UPDATE orchestrator_inputs SET origami_sha256='other'", 'card: inconsistent provenance'),
            ("UPDATE orchestrator_runs SET run_id='other'", 'inconsistent provenance: cases or inputs outside run other'),
            ("INSERT INTO orchestrator_inputs(run_id,stem) SELECT run_id,'ghost' FROM orchestrator_runs", 'cases or inputs outside run'),
            ('UPDATE orchestrator_cases SET json_repeatable=0', 'card: incomplete or inconsistent repeats'),
            ('UPDATE orchestrator_cases SET tango_rgba_repeatable=NULL', 'card: incomplete or inconsistent repeats'),
            ('UPDATE orchestrator_cases SET parity=0', 'card: inconsistent status'),
            ("UPDATE orchestrator_cases SET parity_status='unavailable'", 'card: inconsistent status'),
            ("UPDATE orchestrator_cases SET schedule_sha256='0'", 'card: schedule .* does not match its recorded hash'),
        ])

    def test_schedule_is_read_beside_the_evidence_not_at_its_recorded_path(self):
        moved = self.temp / 'moved'
        shutil.copytree(self.folder, moved)
        self.schedule.parent.rename(self.temp / 'elsewhere')
        raw = self.connect(moved / 'evidence.sqlite3')
        recorded, = raw.execute('SELECT schedule_path FROM orchestrator_cases').fetchone()
        self.assertFalse(Path(recorded).exists())
        self.collect(raw)

    def test_local_schedule_must_be_the_recorded_one(self):
        def link(path):
            path.rename(path.with_name('held.json'))
            path.symlink_to(path.with_name('held.json'))

        def link_folder(path):
            path.parent.rename(path.parent.with_name('held'))
            path.parent.symlink_to(path.parent.with_name('held'))

        for change, reason in [
            (lambda path: path.write_bytes(b' ' + path.read_bytes()), 'card: schedule .* does not match its recorded hash'),
            (lambda path: path.unlink(), 'missing schedule .*schedules'),
            (lambda path: path.parent.rename(path.parent.with_name('held')), 'missing schedule .*schedules'),
            (link, 'schedule must be a file, not a link'),
            (link_folder, 'schedule must be a directory, not a link'),
        ]:
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, reason):
                self.collect(self.trial(change))

    def test_all_four_streams_follow_a_rewritten_schedule(self):
        keyed, slower = schedule(2), schedule(2)
        keyed[1]['events'] = [{'kind': 'keyDown', 'key': 'a'}]
        slower[1]['dt'] = 0.02
        for frames, reason in [(keyed, 'card/1: ref1 events do not match schedule'),
                               (slower, re.escape('card/1: ref1 dt 0.016666667 != schedule 0.02')),
                               (schedule(3), 'card: schedule has 3 frames, not 2')]:
            data = json.dumps(frames).encode()
            raw = self.trial(lambda path: path.write_bytes(data))
            raw.execute('UPDATE orchestrator_cases SET schedule_sha256=?', (run.sha256_bytes(data),))
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, reason):
                self.collect(raw)

    def test_android_schedules_bind_to_rounded_steps(self):
        # verify.py's Android control repeats 1/60 on every frame; captures report every later step rounded to 1e-9.
        frames = [{'dt': DT0, 'events': []} for _ in range(3)]
        frames[1]['events'] = [{'kind': 'down', 'id': 1, 'x': 80, 'y': 616}]
        frames[2]['events'] = [{'kind': 'up', 'id': 1, 'x': 80, 'y': 616}]
        raw, task, code, _ = self.worker('Android', frames)
        self.assertEqual(code, 0)
        text, = raw.execute("SELECT metadata FROM captures WHERE side='tango' AND frame=1").fetchone()
        self.assertEqual(json.loads(text)['dt'], 0.016666667)
        db = self.collect(raw, task, code)
        self.assertEqual(db.execute('SELECT status,frames,events FROM projects').fetchall(), [('pass', 3, 2)])
        self.blocks([
            (edit(1, 'tango2', dt=DT0), re.escape(f'Android/1: tango2 dt {DT0!r} != schedule 0.016666667')),
            (edit(2, 'ref2', events=[]), 'Android/2: ref2 events do not match schedule'),
        ], raw, task, code)

    def test_a_mismatch_cannot_be_republished_as_a_match(self):
        changed = build(schedule(2))
        changed[1] = changed[1][0], pixel(changed[1][1], 2, 0, 0, (255, 0, 0, 255))
        raw, task, code, _ = self.worker(outputs={'tango': changed, 'tango2': changed})
        self.assertEqual(code, 1)
        db = self.collect(raw, task, code)
        self.assertEqual(db.execute('SELECT frame,exact,pixels,worst FROM samples ORDER BY frame').fetchall(),
                         [(0, 1, 0, 0), (1, 0, 1, 254)])
        self.assertEqual(db.execute('SELECT status FROM projects').fetchall(), [('mismatch',)])

        self.blocks([
            ('UPDATE frames SET pixel_mismatch_count=2 WHERE frame=1', 'card/1: pixel metrics do not match'),
            ('UPDATE frames SET worst_error=253 WHERE frame=1', 'card/1: pixel metrics do not match'),
        ], raw, task, code)

        def forge(raw):
            raw.execute("UPDATE frames SET exact=1,status='exact',pixels_equal=1,pixel_mismatch_count=0,worst_error=0 WHERE frame=1")
            raw.execute("UPDATE cases SET status='exact',exact=1,pixel_mismatch_frames=0")
            raw.execute("UPDATE orchestrator_cases SET status='pass',parity=1,parity_status='exact'")
            raw.execute("UPDATE orchestrator_runs SET status='passed',exit_code=0")

        def alias(raw):
            raw.execute("UPDATE captures SET rgba_sha256=? WHERE side IN ('tango','tango2') AND frame=1", (self.digest('ref1', 1, raw),))
            raw.execute('DELETE FROM images WHERE sha256 NOT IN (SELECT rgba_sha256 FROM captures)')

        self.blocks([(forge, re.escape("card/1: frame status 'exact' does not match the retained captures (different)"))], raw, task, 0)
        self.blocks([(alias, re.escape("card/1: frame status 'different' does not match the retained captures (exact)"))], raw, task, code)

    def test_unavailable_only_frames_stay_nonexact(self):
        frames = build(schedule(2))
        mark_unavailable(frames, ['1:0'])
        raw, task, code, _ = self.worker(outputs=dict.fromkeys(run.CAPTURE_LABELS, frames))
        self.assertEqual(code, 1)
        db = self.collect(raw, task, code)
        self.assertEqual(db.execute('SELECT frame,exact,pixels FROM samples ORDER BY frame').fetchall(), [(0, 0, 0), (1, 0, 0)])
        self.assertEqual(db.execute('SELECT status FROM projects').fetchall(), [('unavailable',)])
        self.assertEqual(db.execute('SELECT DISTINCT category,field FROM issues ORDER BY 1').fetchall(),
                         [('unavailable_reference', '1:0'), ('unavailable_tango', '1:0')])
        self.blocks([
            ("UPDATE frames SET exact=1,status='exact' WHERE frame=0",
             re.escape("card/0: frame status 'exact' does not match the retained captures (unavailable)")),
            ("UPDATE frames SET status='different' WHERE frame=1",
             re.escape("card/1: frame status 'different' does not match the retained captures (unavailable)")),
            ('UPDATE frames SET unavailable=0 WHERE frame=1', 'card/1: frame metrics do not match'),
            ("UPDATE cases SET status='exact',exact=1", 'card: comparison record does not match'),
        ], raw, task, code)

    def test_nested_gap_does_not_hide_a_measured_difference(self):
        left, right = build(schedule(2)), build(schedule(2))
        for frame in range(2):
            left[frame][0]['ports']['9.1:8'] = [4]
            right[frame][0]['unavailable'] = ['9.1:8']
        right[1][0]['ports']['1:0'] = [False]
        raw, task, code, _ = self.worker(outputs={'ref1': left, 'ref2': left, 'tango': right, 'tango2': right})
        db = self.collect(raw, task, code)
        self.assertEqual(db.execute('SELECT frame,category,field FROM issues ORDER BY 1,2').fetchall(),
                         [(0, 'unavailable_tango', '9.1:8'), (1, 'ports', 'changed:1:0'), (1, 'unavailable_tango', '9.1:8')])
        self.blocks([
            ("UPDATE frames SET status='different' WHERE frame=0", "card/0: frame status 'different' does not match"),
            ("UPDATE frames SET status='unavailable' WHERE frame=1", "card/1: frame status 'unavailable' does not match"),
        ], raw, task, code)

    def test_different_dimensions_have_no_pixel_metrics(self):
        wide = build(schedule(2), 3, 2)
        raw, task, code, _ = self.worker(outputs={'tango': wide, 'tango2': wide})
        self.assertEqual(code, 1)
        db = self.collect(raw, task, code)
        self.assertEqual(db.execute('SELECT frame,exact,pixels,worst FROM samples ORDER BY frame').fetchall(),
                         [(0, 0, None, None), (1, 0, None, None)])
        self.assertIn(('dimensions', 'width'), db.execute('SELECT category,field FROM issues WHERE frame=0').fetchall())
        self.blocks([
            ('UPDATE frames SET pixel_mismatch_count=0 WHERE frame=0', 'card/0: pixel metrics for images of different sizes'),
            ('UPDATE frames SET pixels_equal=0 WHERE frame=1', 'card/1: pixel metrics for images of different sizes'),
            ("UPDATE frames SET status='unavailable' WHERE frame=1", "card/1: frame status 'unavailable' does not match"),
        ], raw, task, code)


@unittest.skipUnless(SANDBOX, 'run.py refuses to run without sandbox-exec')
class BaselineEvidenceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.temp = Path(folder.name)
        self.folder = self.temp / 'baseline'
        for worker in WORKERS:
            evidence(self.folder / worker / 'evidence.sqlite3', worker)
        with closing(report(self.folder / 'report.sqlite3', verify.comparator_hash())) as db:
            for worker in WORKERS:
                verify.gather(db, self.folder, (worker, 'original', {worker: 2}, []), 0)
            db.commit()
        (self.folder / 'report.sha256').write_text(run.sha256_file(self.folder / 'report.sqlite3'))
        self.report = sqlite3.connect(self.folder / 'report.sqlite3')
        self.addCleanup(self.report.close)

    def trial(self, change):
        folder = self.temp / f'trial-{len(list(self.temp.iterdir()))}'
        shutil.copytree(self.folder, folder, symlinks=True)
        change(folder)
        return folder

    def test_report_binds_each_worker_to_its_evidence_hash(self):
        self.assertEqual(dict(self.report.execute('SELECT worker,evidence FROM workers')),
                         {worker: run.sha256_file(self.folder / worker / 'evidence.sqlite3') for worker in WORKERS})
        verify.check_baseline(self.folder, self.report)

    def test_repartitioned_worker_sets_are_accepted_but_not_gaps_or_unsafe_names(self):
        fixed = list(verify.FIXED_WORKERS)
        for groups in (1, 8):
            verify.check_workers([f'group-{i}' for i in range(groups)] + fixed)
        for names in ([*fixed], ['group-0', 'group-2', *fixed], [f'group-{i}' for i in range(9)] + fixed,
                      ['group-0', *fixed, 'movie'], ['group-0', 'opening', 'android'], ['group-0', '../movie', 'opening', 'android'],
                      ['group-0', 'group-1/..', *fixed]):
            with self.subTest(names=names), self.assertRaisesRegex(ValueError, 'unexpected worker set'):
                verify.check_workers(names)

    def test_missing_changed_swapped_or_pending_evidence_blocks(self):
        def update(folder):
            with closing(sqlite3.connect(folder / 'group-0' / 'evidence.sqlite3')) as raw:
                raw.execute('UPDATE captures SET metadata=\'{"events": [1]}\' WHERE frame=0')
                raw.commit()

        def flip(folder):
            path = folder / 'group-1' / 'evidence.sqlite3'
            data = bytearray(path.read_bytes())
            data[-1] ^= 1
            path.write_bytes(data)

        def swap(folder):
            first, second = (folder / worker / 'evidence.sqlite3' for worker in ('group-0', 'group-1'))
            first.rename(folder / 'held')
            second.rename(first)
            (folder / 'held').rename(second)

        def link(folder):
            path = folder / 'opening' / 'evidence.sqlite3'
            path.rename(folder / 'opening.sqlite3')
            path.symlink_to(folder / 'opening.sqlite3')

        def wal(folder):
            path = folder / 'android' / 'evidence.sqlite3'
            with closing(sqlite3.connect(path)) as raw:
                self.assertEqual(raw.execute('PRAGMA journal_mode=WAL').fetchone(), ('wal',))
            # Isolate the header check from sidecars that a persistent-WAL SQLite build may keep.
            for suffix in ('-wal', '-shm'):
                Path(f'{path}{suffix}').unlink(missing_ok=True)

        for change, reason in [
            (lambda folder: (folder / 'group-1' / 'evidence.sqlite3').unlink(), 'missing worker evidence .*group-1'),
            (lambda folder: shutil.rmtree(folder / 'movie'), 'missing worker evidence .*movie'),
            (update, 'group-0 evidence changed'),
            (flip, 'group-1 evidence changed'),
            (swap, 'group-0 evidence changed'),
            (link, 'not a link'),
            (wal, 'not a rollback-journal SQLite database'),
            (lambda folder: (folder / 'android' / 'evidence.sqlite3-wal').write_bytes(b''), 'pending wal'),
            (lambda folder: (folder / 'movie' / 'evidence.sqlite3-journal').write_bytes(b''), 'pending journal'),
        ]:
            with self.subTest(reason=reason):
                folder = self.trial(change)
                with self.assertRaisesRegex(ValueError, reason):
                    verify.check_baseline(folder, self.report)

    def test_moved_baseline_needs_its_own_schedules_and_digest(self):
        rules = verify.comparator_hash()
        moved = self.trial(lambda folder: None)
        path = moved / 'report.sqlite3'
        verify.check_report(path, rules)
        schedule_path = moved / 'movie' / 'schedules' / f"{run.safe_name('movie')}.json"
        schedule_path.write_text('[]')
        with self.assertRaisesRegex(ValueError, 'movie/movie: schedule .*recorded hash'):
            verify.check_report(path, rules)
        schedule_path.unlink()
        with self.assertRaisesRegex(ValueError, 'missing schedule'):
            verify.check_report(path, rules)
        seal = path.with_suffix('.sha256')
        seal.unlink()
        seal.symlink_to(self.folder / seal.name)
        with self.assertRaisesRegex(ValueError, 'report digest must be a file'):
            verify.check_report(path, rules)

    def test_report_worker_records_must_cover_the_evidence(self):
        for sql, reason in [
            ("DELETE FROM workers WHERE worker='android'", 'unexpected worker set'),
            ("UPDATE workers SET worker='../group-1' WHERE worker='group-1'", 'unexpected worker set'),
            ("DELETE FROM projects WHERE worker='movie'", 'incomplete baseline: projects'),
            ("UPDATE workers SET evidence=(SELECT evidence FROM workers WHERE worker='group-1') WHERE worker='group-0'",
             'group-0 evidence changed'),
        ]:
            with self.subTest(sql=sql):
                self.report.execute(sql)
                with self.assertRaisesRegex(ValueError, reason):
                    verify.check_baseline(self.folder, self.report)
                self.report.rollback()

    def test_evidence_changed_during_collection_blocks(self):
        def tamper(db, raw, task, code):
            with closing(sqlite3.connect(self.folder / 'opening' / 'evidence.sqlite3')) as writer:
                writer.execute("UPDATE orchestrator_cases SET trace='changed'")
                writer.commit()

        with closing(report(':memory:')) as db, mock.patch.object(verify, 'collect', side_effect=tamper):
            with self.assertRaisesRegex(ValueError, 'opening: evidence changed during collection'):
                verify.gather(db, self.folder, ('opening', 'opening', {'opening': 2}, []), 0)
            self.assertEqual(db.execute('SELECT count(*) FROM workers').fetchone(), (0,))

    def test_edited_metrics_and_replaced_reports_block(self):
        path = self.folder / 'report.sqlite3'
        rules = verify.comparator_hash()
        original = verify.check_report(path, rules)
        self.report.execute('UPDATE samples SET pixels=800 WHERE frame=1')
        self.report.commit()
        with self.assertRaisesRegex(ValueError, 'report changed since publication'):
            verify.check_report(path, rules)
        path.with_suffix('.sha256').write_text(run.sha256_file(path))
        with self.assertRaisesRegex(ValueError, 'report replaced during replay'):
            verify.check_report(path, rules, original)

    def test_baseline_evidence_is_checked_before_candidate_work(self):
        (self.folder / 'group-1' / 'evidence.sqlite3').unlink()
        destination = self.temp / 'candidate'
        self.addCleanup(os.umask, os.umask(0o077))
        stderr = io.StringIO()
        with mock.patch.object(verify, 'build_tango') as build, redirect_stderr(stderr):
            code = verify.main(['examples', 'templates', 'reference', str(destination), '--baseline', str(self.folder)])
        self.assertEqual(code, 2)
        self.assertIn('missing worker evidence', stderr.getvalue())
        build.assert_not_called()
        self.assertFalse(destination.exists())


class CheckpointTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / 'baseline.sqlite3'
        self.old = sqlite3.connect(self.path)
        self.new = sqlite3.connect(':memory:', uri=True)
        for db, binary in [(self.old, 'before'), (self.new, 'after')]:
            self.addCleanup(db.close)
            db.executescript(verify.SCHEMA)
            db.execute("INSERT INTO build VALUES('origami',?,'srgb','composited',31,'rules')", (binary,))
            db.execute("INSERT INTO projects VALUES('original','card','source','preview','schedule',2,1,'group-1','pass')")
            db.executemany("INSERT INTO samples VALUES('original','card',?,'metadata','image',1,1,1,0,0,'left','picture')", [(0,), (1,)])

    def compare(self):
        self.old.commit()
        verify.compare_baseline(self.new, self.path)
        with redirect_stdout(io.StringIO()):
            return verify.summarize(self.new)

    def changes(self):
        return self.new.execute('SELECT frame,category,field FROM changes ORDER BY frame,category').fetchall()

    def test_build_failure_leaves_destination_available_for_retry(self):
        destination = self.path.parent / 'result'
        failure = subprocess.CalledProcessError(1, 'swift test')
        self.addCleanup(os.umask, os.umask(0o077))
        with mock.patch.object(verify, 'build_tango', side_effect=failure), redirect_stderr(io.StringIO()):
            code = verify.main(['examples', 'templates', 'reference', str(destination), '--initial'])
        self.assertEqual(code, 2)
        self.assertFalse(destination.exists())

    def test_repartition_and_changed_tango_are_comparable(self):
        self.new.execute("UPDATE projects SET worker='group-2'")
        self.assertEqual(self.compare(), 0)

    def test_improvements_cannot_cancel_a_regression(self):
        self.old.execute('UPDATE samples SET pixels=200,worst=150,exact=0 WHERE frame=0')
        self.new.execute('UPDATE samples SET pixels=1,worst=1,exact=0 WHERE frame=1')
        self.assertEqual(self.compare(), 3)
        self.assertEqual(self.changes(), [(1, 'pixels', '0 -> 1'), (1, 'worst', '0 -> 1')])

    def test_new_port_failure_at_unchanged_count(self):
        for db, port in [(self.old, 'changed:3:1'), (self.new, 'changed:3:2')]:
            db.execute('UPDATE samples SET exact=0 WHERE frame=1')
            db.execute("INSERT INTO issues VALUES('original','card',1,'ports',?)", (port,))
        self.assertEqual(self.compare(), 3)
        self.assertEqual(self.changes(), [(1, 'ports', 'changed:3:2')])

    def test_unavailable_is_not_exact_even_when_unchanged(self):
        for db in (self.old, self.new):
            db.execute('UPDATE samples SET exact=0')
            db.execute("INSERT INTO issues VALUES('original','card',1,'unavailable_reference','gestures')")
        self.assertEqual(self.compare(), 1)
        self.assertEqual(self.changes(), [])

    def test_reference_drift_and_flaky_candidate_are_not_regressions_or_passes(self):
        self.new.execute("UPDATE samples SET image='moved' WHERE frame=0")
        self.new.execute('UPDATE samples SET tango_stable=0,pixels=2,exact=0 WHERE frame=1')
        self.assertEqual(self.compare(), 1)
        self.assertEqual([(i, cat) for i, cat, _ in self.changes()], [(0, 'incomparable'), (1, 'incomparable')])

    def test_prior_instability_does_not_grant_a_pass(self):
        self.old.execute('UPDATE samples SET ref_stable=0')
        self.assertEqual(self.compare(), 1)

    def test_fixed_candidate_can_match_a_stable_reference(self):
        self.old.execute('UPDATE samples SET tango_stable=0,exact=0')
        self.assertEqual(self.compare(), 0)

    def test_changed_existing_mismatch_is_visible_without_guessing_direction(self):
        for db in (self.old, self.new):
            db.execute('UPDATE samples SET exact=0,pixels=10,worst=15')
            db.execute("INSERT INTO issues VALUES('original','card',1,'layers','1:0.x')")
        self.new.execute("UPDATE samples SET tango_metadata='moved',tango_image='updated' WHERE frame=1")
        self.assertEqual(self.compare(), 1)
        self.assertEqual(self.changes(), [])
        self.assertEqual(self.new.execute('SELECT frame,metadata,image FROM changed_outputs').fetchall(), [(1, 1, 1)])

    def test_incompatible_baselines_block(self):
        for sql in ["UPDATE build SET reference='other'", 'UPDATE build SET seed=9', "UPDATE build SET comparator='other'",
                    "UPDATE projects SET schedule='other'", "UPDATE projects SET source='other'",
                    'DELETE FROM samples WHERE frame=1', 'DELETE FROM projects']:
            with self.subTest(sql=sql):
                self.old.commit()
                self.new.commit()
                self.new.execute(sql)
                with self.assertRaisesRegex(ValueError, 'incompatible baseline'):
                    verify.compare_baseline(self.new, self.path)
                self.new.rollback()
                self.new.execute('DETACH DATABASE prior')


if __name__ == '__main__':
    unittest.main()
