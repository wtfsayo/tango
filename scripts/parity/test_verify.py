import io
import os
from contextlib import closing, redirect_stderr, redirect_stdout
from pathlib import Path
import shutil
import sqlite3
import subprocess
import tempfile
import unittest
from unittest import mock
import zlib

import compare
import run
import verify


WORKERS = ('group-0', 'group-1', 'opening', 'android', 'movie')


def evidence(path, name, frames=2):
    """A worker database as run.py and compare.py leave it for one passing project."""
    path.parent.mkdir(parents=True)
    with closing(sqlite3.connect(path)) as raw:
        raw.executescript(run.SCHEMA)
        raw.execute(compare.CASE_DDL)
        raw.execute(compare.FRAME_DDL)
        raw.execute('''INSERT INTO orchestrator_runs(run_id,reference_sha256,tango_sha256,color_mode,capture_mode,random_seed,status,exit_code)
                       VALUES('run','reference','tango','srgb','composited',31,'passed',0)''')
        raw.execute("INSERT INTO orchestrator_inputs(run_id,stem,origami_sha256,preview_sha256) VALUES('run',?,'source','preview')", (name,))
        raw.execute('''INSERT INTO orchestrator_cases(run_id,case_id,stem,schedule_sha256,frame_count,origami_sha256,repeatable,tango_repeatable,status)
                       VALUES('run',?,?,'schedule',?,'source',1,1,'pass')''', (name, name, frames))
        raw.executemany('INSERT INTO invocations(case_id,side,exit_code) VALUES(?,?,0)', [(name, side) for side in run.CAPTURE_LABELS])
        for frame in range(frames):
            pixels = f'{name}:{frame}'.encode()
            digest = run.sha256_bytes(pixels)
            raw.execute('INSERT INTO images VALUES(?,?)', (digest, zlib.compress(pixels)))
            raw.executemany('INSERT INTO captures VALUES(?,?,?,?,?)',
                            [(name, side, frame, '{"events": []}', digest) for side in run.CAPTURE_LABELS])
            raw.execute("INSERT INTO frames(case_id,frame,exact,status,pixel_mismatch_count,worst_error) VALUES(?,?,1,'exact',0,0)", (name, frame))
        raw.commit()


def report(path, comparator='rules'):
    db = sqlite3.connect(path)
    db.executescript(verify.SCHEMA)
    db.execute("INSERT INTO build VALUES('reference','tango','srgb','composited',31,?)", (comparator,))
    return db


class CollectionTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = Path(folder.name) / 'group-0' / 'evidence.sqlite3'
        evidence(path, 'card')
        self.raw = sqlite3.connect(path)
        self.report = report(':memory:')
        for db in (self.raw, self.report):
            self.addCleanup(db.close)
        self.report.commit()
        self.task = ('group-0', 'original', {'card': 2}, [])

    def blocks(self, cases):
        verify.collect(self.report, self.raw, self.task, 0)
        self.report.rollback()
        for change, reason in cases:
            with self.subTest(reason=reason):
                change()
                with self.assertRaisesRegex(ValueError, reason):
                    verify.collect(self.report, self.raw, self.task, 0)
                self.raw.rollback()
                self.report.rollback()

    def replace_image(self, payload):
        digest = run.sha256_bytes(b'card:1')
        original, = self.raw.execute('SELECT rgba_zlib FROM images WHERE sha256=?', (digest,)).fetchone()
        return lambda: self.raw.execute('UPDATE images SET rgba_zlib=? WHERE sha256=?', (payload(original), digest))

    def test_corrupt_retained_images_block(self):
        self.blocks([
            (self.replace_image(lambda data: b'\0' + data[1:]), 'corrupt image .*: Error'),
            (self.replace_image(lambda data: data[:-4]), 'corrupt image .*: truncated or trailing bytes'),
            (self.replace_image(lambda data: data + b'\0'), 'corrupt image .*: truncated or trailing bytes'),
            (self.replace_image(lambda data: zlib.compress(b'card:0')), 'corrupt image .*: pixels hash to'),
            (self.replace_image(lambda data: 'text'), 'corrupt image .*: a bytes-like object is required'),
        ])

    def test_orphan_images_and_captures_block(self):
        stray = run.sha256_bytes(b'stray')
        image = run.sha256_bytes(b'card:0')
        self.blocks([
            (lambda: self.raw.execute('INSERT INTO images VALUES(?,?)', (stray, zlib.compress(b'stray'))), f'orphan image {stray}'),
            (lambda: self.raw.execute("INSERT INTO captures VALUES('card','ref1',2,'{}',?)", (image,)), 'captures outside'),
            (lambda: self.raw.execute("INSERT INTO captures VALUES('ghost','tango',0,'{}',?)", (image,)), 'captures outside'),
            (lambda: self.raw.execute("INSERT INTO captures VALUES('card','tango3',0,'{}',?)", (image,)), 'captures outside'),
        ])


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
