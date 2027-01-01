import io
import os
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unittest
from unittest import mock

import verify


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
