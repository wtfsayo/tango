#!/usr/bin/env python3
"""Replay the Origami welcome examples and independent controls, optionally against a previous run."""
import argparse
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import shutil
import sqlite3
import stat
import subprocess
import sys
import zipfile
import zlib
from contextlib import closing

from observations import differences
from run import CAPTURE_LABELS, FILE_LIMIT, SCRIPT_DIR, corpus_schedule, sha256_bytes, sha256_file


SCHEMA = """
CREATE TABLE build(reference TEXT, tango TEXT, color TEXT, compositor TEXT, seed INTEGER, comparator TEXT);
CREATE TABLE projects(suite TEXT, name TEXT, source TEXT, preview TEXT, schedule TEXT,
    frames INTEGER, events INTEGER, worker TEXT, status TEXT, PRIMARY KEY(suite,name));
CREATE TABLE samples(suite TEXT, name TEXT, frame INTEGER, reference TEXT, image TEXT,
    ref_stable INTEGER, tango_stable INTEGER, exact INTEGER, pixels INTEGER, worst INTEGER,
    tango_metadata TEXT, tango_image TEXT,
    PRIMARY KEY(suite,name,frame));
CREATE TABLE issues(suite TEXT, name TEXT, frame INTEGER, category TEXT, field TEXT,
    PRIMARY KEY(suite,name,frame,category,field)) WITHOUT ROWID;
CREATE TABLE changes(suite TEXT, name TEXT, frame INTEGER, category TEXT, field TEXT);
CREATE TABLE changed_outputs(suite TEXT, name TEXT, frame INTEGER, metadata INTEGER, image INTEGER,
    PRIMARY KEY(suite,name,frame)) WITHOUT ROWID;
CREATE TABLE workers(worker TEXT PRIMARY KEY, evidence TEXT NOT NULL) WITHOUT ROWID;
"""
FIXED_WORKERS = ('opening', 'android', 'movie')


def comparator_hash():
    files = ('compare.py', 'observations.py', 'run.py', 'verify.py')
    return sha256_bytes(''.join(sha256_file(SCRIPT_DIR / file) for file in files).encode())


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def video_control(source, folder):
    # In the pinned welcome movie, Playback is a unique int64 default in the
    # FlatBuffer. Change asynchronous (1) to synchronous (0) only in the control.
    require(sha256_file(source) == 'f26a469e06c65ad8b4c3ee5053d28706eaf3fb69d6dd507a3977a21f88369152',
            'unexpected Component_Video archive; recheck the Playback field before generating the control')
    folder.mkdir()
    target = folder / source.name
    with zipfile.ZipFile(source) as original, zipfile.ZipFile(target, 'x') as output:
        for entry in original.infolist():
            data = original.read(entry)
            if entry.filename == 'Component_Video.diamond/graph':
                offset = 854072
                require(data[offset] == 1, 'unexpected Playback mode')
                data = data[:offset] + b'\0' + data[offset + 1:]
            output.writestr(entry, data)
    preview = source.with_name('.Component_Video.png')
    if preview.is_file():
        shutil.copyfile(preview, folder / preview.name)
    return target


def plan(examples, templates, root, jobs):
    traces = json.loads((SCRIPT_DIR / 'inputs.json').read_bytes())
    files = list(examples.rglob('*.origami'))
    require(len(files) == len(traces) == 69 and {p.stem for p in files} == traces.keys(),
            'expected exactly the 69 originals named in inputs.json')
    lengths = {name: len(corpus_schedule(rows)) for name, rows in traces.items()}
    groups, loads = [[] for _ in range(jobs)], [0] * jobs
    for name in sorted(lengths, key=lengths.get, reverse=True):
        index = loads.index(min(loads))
        groups[index].append(name)
        loads[index] += lengths[name]
    for i, group in enumerate(groups):
        selection = root / f'group-{i}.json'
        selection.write_text(json.dumps(group))
        yield f'group-{i}', 'original', {name: lengths[name] for name in group}, ['--corpus', '--case-file', selection]

    yield 'opening', 'opening', {'iOS': 2, 'macOS': 2, 'Android': 2}, ['--origami', templates]
    android = [{'dt': 1 / 60, 'events': []} for _ in range(55)]
    for finger, (x, start, end) in enumerate(((280, 3, 5), (180, 8, 10), (80, 13, 15), (180, 18, 52)), 1):
        for kind, frame in [('down', start), ('up', end)]:
            android[frame]['events'].append(dict(kind=kind, id=finger, x=x, y=616))
    schedule = root / 'android.json'
    schedule.write_text(json.dumps(android))
    yield 'android', 'android', {'Android': len(android)}, ['--origami', templates / 'Android.origami', '--schedule', schedule]
    movie = video_control(next(p for p in files if p.stem == 'Component_Video'), root / 'synchronous')
    yield 'movie', 'movie', {movie.stem: lengths[movie.stem]}, ['--origami', movie, '--corpus']


def build_tango(args):
    repo = SCRIPT_DIR.parent.parent
    env = dict(os.environ, TANGO_ORIGAMI_EXAMPLES=str(args.examples.resolve()),
               TANGO_ORIGAMI_TEMPLATES=str(args.templates.resolve()))
    subprocess.run(['swift', 'test', '-j', str(args.jobs), '--filter', 'Origami'],
                   cwd=repo, env=env, check=True)
    subprocess.run(['bash', SCRIPT_DIR / 'build-tango.sh'], cwd=repo, check=True)
    return repo / '.build/debug/tango-capture'


def capture(args, task):
    worker, _, _, flags = task
    dest = args.destination / worker
    command = [sys.executable, '-u', SCRIPT_DIR / 'run.py', args.examples, args.reference, args.tango,
               dest, '--srgb', '--composited', '--seed', '31', *flags]
    log = dest.with_suffix('.log')
    with log.open('x') as stream:
        code = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT).returncode
    require(code in (0, 1), f'{worker} exited {code}; see {log}')
    return code


FRAMES = """
SELECT f.frame,f.exact,f.pixel_mismatch_count,f.worst_error,
       r.metadata,t.metadata,r.rgba_sha256,t.rgba_sha256,
       r.metadata=r2.metadata AND r.rgba_sha256=r2.rgba_sha256,
       t.metadata=t2.metadata AND t.rgba_sha256=t2.rgba_sha256
FROM frames f
JOIN captures r USING(case_id,frame) JOIN captures r2 USING(case_id,frame)
JOIN captures t USING(case_id,frame) JOIN captures t2 USING(case_id,frame)
WHERE f.case_id=? AND f.status!='invalid' AND r.side='ref1' AND r2.side='ref2'
    AND t.side='tango' AND t2.side='tango2' ORDER BY f.frame
"""


def collect(db, raw, task, code):
    worker, suite, expected, _ = task
    build, = db.execute('SELECT reference,tango,color,compositor,seed FROM build')
    run, = raw.execute('SELECT reference_sha256,tango_sha256,color_mode,capture_mode,random_seed,status,exit_code FROM orchestrator_runs')
    require(run == (*build, 'failed' if code else 'passed', code), f'{worker}: mixed binaries, settings or exit status')
    cases = raw.execute('''SELECT case_id,frame_count,c.origami_sha256,i.preview_sha256,schedule_sha256,status,
                                  repeatable,tango_repeatable FROM orchestrator_cases c JOIN orchestrator_inputs i USING(run_id,stem)''').fetchall()
    require({name: count for name, count, *_ in cases} == expected, f'{worker}: wrong projects or schedule lengths')
    invocations = {(name, side) for name in expected for side in CAPTURE_LABELS}
    for name, side, exit_code, error in raw.execute('SELECT case_id,side,exit_code,error FROM invocations'):
        require((name, side) in invocations and exit_code == 0 and error is None,
                f'{worker}: unexpected or failed invocation {name}/{side}')
        invocations.remove((name, side))
    require(not invocations, f'{worker}: missing invocations {sorted(invocations)}')
    require(not raw.execute('''SELECT 1 FROM captures c WHERE NOT EXISTS
                (SELECT 1 FROM images i WHERE i.sha256=c.rgba_sha256) LIMIT 1''').fetchone(),
            f'{worker}: missing image data')
    orphan = raw.execute('SELECT sha256 FROM images EXCEPT SELECT rgba_sha256 FROM captures LIMIT 1').fetchone()
    require(orphan is None, f'{worker}: orphan image {orphan and orphan[0]} has no capture')
    for name, count, source, preview, schedule, status, ref_repeat, tango_repeat in cases:
        n = events = 0
        ref_ok = tango_ok = exact = True
        for frame, same, pixels, worst, left, right, image, tango_image, r_ok, t_ok in raw.execute(FRAMES, (name,)):
            require(frame == n, f'{worker}/{name}: missing frame {n}')
            ref, tango = json.loads(left), json.loads(right)
            events += len(ref['events'])
            ref_ok = ref_ok and r_ok
            tango_ok = tango_ok and t_ok
            exact = exact and same
            key = suite, name, frame
            db.execute('INSERT INTO samples VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
                       (*key, sha256_bytes(left.encode()), image, r_ok, t_ok, same and r_ok and t_ok,
                        pixels, worst, sha256_bytes(right.encode()), tango_image))
            if not same:
                issues = differences(ref, tango)
                db.executemany('INSERT INTO issues VALUES(?,?,?,?,?)', ((*key, *issue) for issue in issues))
            n += 1
        require(n == count and (ref_ok, tango_ok) == (ref_repeat, tango_repeat), f'{worker}/{name}: incomplete or inconsistent repeats')
        require(status != 'blocked' and (status == 'pass') == bool(exact and ref_ok and tango_ok), f'{worker}/{name}: inconsistent status')
        db.execute('INSERT INTO projects VALUES(?,?,?,?,?,?,?,?,?)', (suite, name, source, preview, schedule, count, events, worker, status))
    # The frame join above already required every expected primary key on all four sides.
    total, = raw.execute('SELECT count(*) FROM captures').fetchone()
    require(total == len(CAPTURE_LABELS) * sum(expected.values()),
            f'{worker}: captures outside the expected projects, sides or frames')
    # Every retained image is unique by primary key, so each payload is inflated once.
    for digest, payload in raw.execute('SELECT sha256,rgba_zlib FROM images'):
        inflate = zlib.decompressobj()
        try:
            pixels = inflate.decompress(payload, FILE_LIMIT + 1)
        except (TypeError, zlib.error) as error:
            raise ValueError(f'{worker}: corrupt image {digest}: {error}') from None
        require(len(pixels) <= FILE_LIMIT, f'{worker}: oversized image {digest}')
        require(inflate.eof and not inflate.unused_data, f'{worker}: corrupt image {digest}: truncated or trailing bytes')
        actual = sha256_bytes(pixels)
        require(actual == digest, f'{worker}: corrupt image {digest}: pixels hash to {actual}')
    require(bool(code) == any(row[5] != 'pass' for row in cases), f'{worker}: inconsistent verdict')


def evidence_digest(path):
    """Hash a worker database SQLite reads from this one file: rollback-journal format and no sidecars."""
    for item, kind, test in [(path.parent, 'directory', stat.S_ISDIR), (path, 'file', stat.S_ISREG)]:
        try:
            info = os.lstat(item)
        except FileNotFoundError:
            raise ValueError(f'missing worker evidence {item}') from None
        require(test(info.st_mode), f'worker evidence must be a {kind}, not a link or special file: {item}')
    for suffix in ('-journal', '-wal', '-shm'):
        require(not os.path.lexists(f'{path}{suffix}'), f'worker evidence has a pending {suffix[1:]} file: {path}{suffix}')
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        header = handle.read(100)
        # Bytes 18 and 19 are the write and read versions: 1 is a rollback journal, 2 is WAL.
        require(len(header) == 100 and header[:16] == b'SQLite format 3\0' and header[18:20] == b'\1\1',
                f'worker evidence is not a rollback-journal SQLite database: {path}')
        digest.update(header)
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def gather(db, root, task, code):
    worker = task[0]
    path = root / worker / 'evidence.sqlite3'
    digest = evidence_digest(path)
    with closing(sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)) as raw:
        collect(db, raw, task, code)
    require(evidence_digest(path) == digest, f'{worker}: evidence changed during collection')
    db.execute('INSERT INTO workers VALUES(?,?)', (worker, digest))


def check_workers(names):
    # Partitioning may change between runs, but only into plan's names: group-0..group-(jobs-1) and the fixed controls.
    groups = sum(isinstance(name, str) and name.startswith('group-') for name in names)
    require(len(names) == len(set(names)) and 1 <= groups <= 8
            and set(names) == {*FIXED_WORKERS, *(f'group-{i}' for i in range(groups))},
            f'unexpected worker set {sorted(map(str, names))}')


def check_baseline(folder, report):
    """Reject a baseline whose raw worker evidence is missing, incomplete, changed or swapped."""
    rows = report.execute('SELECT worker,evidence FROM workers').fetchall()
    names = [worker for worker, _ in rows]
    check_workers(names)
    projects = {worker for worker, in report.execute('SELECT DISTINCT worker FROM projects')}
    require(projects == set(names), f'incomplete baseline: projects were collected from {sorted(map(str, projects))}')
    for worker, digest in rows:
        require(evidence_digest(folder / worker / 'evidence.sqlite3') == digest, f'incomplete baseline: {worker} evidence changed')


def check_report(path, rules, expected=None):
    digest = evidence_digest(path)
    with closing(sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)) as old:
        require(old.execute('SELECT comparator FROM build').fetchall() == [(rules,)],
                'incompatible baseline: comparison rules changed; rerun with --initial')
        require(digest == path.with_suffix('.sha256').read_text().strip(),
                'baseline report changed since publication')
        require(expected is None or digest == expected, 'baseline report replaced during replay')
        check_baseline(path.parent, old)
    return digest


def compare_baseline(db, baseline):
    db.execute('ATTACH DATABASE ? AS prior', (baseline.resolve().as_uri() + '?mode=ro',))
    for columns, table in [('reference,color,compositor,seed,comparator', 'build'),
                           ('suite,name,source,preview,schedule,frames,events', 'projects'),
                           ('suite,name,frame', 'samples')]:
        query = f'SELECT {columns} FROM {table}'
        old = f'SELECT {columns} FROM prior.{table}'
        require(not db.execute(f'{query} EXCEPT {old}').fetchone() and not db.execute(f'{old} EXCEPT {query}').fetchone(),
                f'incompatible baseline: {table} changed')
    # A different oracle cannot establish either improvement or regression.
    db.executescript('''
    CREATE TEMP VIEW paired AS SELECT s.*,p.pixels AS old_pixels,p.worst AS old_worst,
        s.reference=p.reference AND s.image=p.image AND p.ref_stable AS same_reference,
        p.tango_stable AND s.ref_stable AND s.tango_stable AND s.reference=p.reference
            AND s.image=p.image AND p.ref_stable AS comparable,
        s.tango_metadata!=p.tango_metadata AS metadata_changed, s.tango_image!=p.tango_image AS image_changed
        FROM samples s JOIN prior.samples p USING(suite,name,frame);
    INSERT INTO changes SELECT suite,name,frame,'incomparable','unstable capture or reference changed'
        FROM paired WHERE NOT comparable AND NOT (same_reference AND ref_stable AND tango_stable AND exact);
    INSERT INTO changed_outputs SELECT suite,name,frame,metadata_changed,image_changed
        FROM paired WHERE comparable AND (metadata_changed OR image_changed);
    INSERT INTO changes SELECT suite,name,frame,'pixels',printf('%d -> %d',old_pixels,pixels)
        FROM paired WHERE comparable AND pixels>old_pixels;
    INSERT INTO changes SELECT suite,name,frame,'worst',printf('%d -> %d',old_worst,worst)
        FROM paired WHERE comparable AND worst>old_worst;
    INSERT INTO changes SELECT i.* FROM issues i JOIN paired USING(suite,name,frame)
        WHERE comparable EXCEPT SELECT * FROM prior.issues;
    ''')


def verdict(regressions, unstable, drift, mismatches):
    if regressions > 0:
        return 3
    return int(unstable + drift > 0 or mismatches > 0)


def summarize(db):
    for row in db.execute('''SELECT suite,count(*),sum(events>0),sum(status='pass'),sum(frames)
                             FROM projects GROUP BY suite'''):
        print('%s: projects=%d with_input=%d exact=%d frames=%d' % row)
    for row in db.execute('''SELECT suite,count(*),sum(not ref_stable),sum(not tango_stable),
                             sum(ref_stable AND tango_stable AND pixels=0),sum(ref_stable AND tango_stable AND exact)
                             FROM samples GROUP BY suite'''):
        print('%s: frames=%d unstable_reference=%d unstable_tango=%d stable_pixel_matches=%d stable_exact=%d' % row)
    for row in db.execute('SELECT category,count(*) FROM issues GROUP BY category'):
        print('%s: %d observations' % row)
    for row in db.execute('SELECT suite,name,min(frame),category,count(*) FROM changes GROUP BY suite,name,category ORDER BY 1,2,3'):
        print('%s/%s: first frame=%d %s=%d' % row)
    regressions, drift = db.execute("SELECT count(*) FILTER(WHERE category!='incomparable'),count(*) FILTER(WHERE category='incomparable') FROM changes").fetchone()
    unstable, mismatches = db.execute('SELECT count(*) FILTER(WHERE NOT ref_stable OR NOT tango_stable),count(*) FILTER(WHERE NOT exact) FROM samples').fetchone()
    if any(name == 'prior' for _, name, _ in db.execute('PRAGMA database_list')):
        changed, = db.execute('SELECT count(*) FROM changed_outputs').fetchone()
        print(f'changed_output_frames={changed} regressions={regressions} incomparable={drift}')
    print(f'unstable={unstable} nonexact={mismatches}')
    return verdict(regressions, unstable, drift, mismatches)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('examples', 'templates', 'reference', 'destination'):
        parser.add_argument(key, type=Path)
    parser.add_argument('--tango', type=Path, help='measure an existing binary instead of testing and rebuilding Tango')
    checkpoint = parser.add_mutually_exclusive_group(required=True)
    checkpoint.add_argument('--baseline', type=Path, help='previous verification directory (never modified)')
    checkpoint.add_argument('--initial', action='store_true', help='first measurement, no regression claim')
    parser.add_argument('--jobs', type=int, default=4, choices=range(1, 9))
    args = parser.parse_args(argv)
    os.umask(0o077)
    root = args.destination
    try:
        require(not root.exists(), f'destination already exists: {root}')
        rules = comparator_hash()
        if args.baseline:
            baseline = args.baseline / 'report.sqlite3'
            require(baseline.is_file(), 'missing baseline report')
            baseline_digest = check_report(baseline, rules)
        if args.tango is None:
            args.tango = build_tango(args)
        else:
            print('Prebuilt Tango: skipping Swift tests and build.', flush=True)
        build = sha256_file(args.reference), sha256_file(args.tango), 'srgb', 'composited', 31, rules
        require(build[0] != build[1], 'the two capture binaries must be different')
        root.mkdir(parents=True)
        tasks = list(plan(args.examples, args.templates, root, args.jobs))
        with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
            codes = list(pool.map(lambda task: capture(args, task), tasks))
        require(build[:2] == (sha256_file(args.reference), sha256_file(args.tango)), 'capture binaries changed during replay')
        require(rules == comparator_hash(), 'comparison rules changed during replay')
        report = root / 'report.sqlite3'
        pending = root / 'incomplete.sqlite3'
        with closing(sqlite3.connect(pending, uri=True)) as db:
            db.executescript(SCHEMA)
            with db:
                db.execute('INSERT INTO build VALUES(?,?,?,?,?,?)', build)
                for task, code in zip(tasks, codes):
                    gather(db, root, task, code)
                if args.baseline:
                    compare_baseline(db, baseline)
                    check_report(baseline, rules, baseline_digest)
                else:
                    print('No baseline: measuring parity only, not checking regressions.')
                result = summarize(db)
        report.with_suffix('.sha256').write_text(evidence_digest(pending) + '\n')
        pending.rename(report)
        print(f'report={report}')
        return result
    except (OSError, ValueError, sqlite3.Error, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        print(f'blocked: {error}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
