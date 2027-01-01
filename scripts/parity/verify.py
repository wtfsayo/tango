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

from compare import _check_size, _frame, _pairs, _pixels, _reject, _schedule_errors, observation_mismatch, read_schedule
from observations import differences
from run import CAPTURE_LABELS, FILE_LIMIT, SCRIPT_DIR, corpus_schedule, safe_name, sha256_bytes, sha256_file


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
SELECT f.frame,f.exact,f.status,f.pixels_equal,f.pixel_mismatch_count,f.worst_error,
       f.reference_present,f.tango_present,f.width_reference,f.height_reference,f.width_tango,f.height_tango,
       f.bytes_reference,f.bytes_tango,f.dt_reference,f.dt_tango,f.layers_reference,f.layers_tango,
       f.ports_reference,f.ports_tango,f.gestures_reference,f.gestures_tango,f.animations_reference,
       f.animations_tango,f.unavailable,f.error,
       r.metadata,r.rgba_sha256,r2.metadata,r2.rgba_sha256,t.metadata,t.rgba_sha256,t2.metadata,t2.rgba_sha256
FROM frames f
JOIN captures r USING(case_id,frame) JOIN captures r2 USING(case_id,frame)
JOIN captures t USING(case_id,frame) JOIN captures t2 USING(case_id,frame)
WHERE f.case_id=? AND r.side='ref1' AND r2.side='ref2' AND t.side='tango' AND t2.side='tango2' ORDER BY f.frame
"""
COMPARISONS = """
SELECT case_id,schedule,reference_dir,tango_dir,repeatability,status,exact,unavailable,schedule_frames,
       reference_frames,tango_frames,frames_compared,pixel_mismatch_frames,error FROM cases
"""


def check_real(path, what):
    """Require a regular file in a real directory: links could point outside the folder being checked."""
    for item, kind, test in [(path.parent, 'directory', stat.S_ISDIR), (path, 'file', stat.S_ISREG)]:
        try:
            info = os.lstat(item)
        except FileNotFoundError:
            raise ValueError(f'missing {what} {item}') from None
        require(test(info.st_mode), f'{what} must be a {kind}, not a link or special file: {item}')


def evidence_folder(raw):
    file = next((file for _, name, file in raw.execute('PRAGMA database_list') if name == 'main'), '')
    require(file, 'worker evidence must be a database file')
    return Path(file).parent


def checked_schedule_path(folder, name, recorded, where):
    # A moved baseline's recorded absolute paths point at the old directory.
    path = folder / 'schedules' / f'{safe_name(name)}.json'
    check_real(path, 'schedule')
    require(sha256_file(path) == recorded, f'{where}: schedule {path} does not match its recorded hash')
    return path


def local_schedule(folder, name, recorded, where):
    path = checked_schedule_path(folder, name, recorded, where)
    try:
        return read_schedule(path)
    except (TypeError, ValueError) as error:
        raise ValueError(f'{where}: schedule: {error}') from None


def image_bytes(raw, worker, digest):
    payload, = raw.execute('SELECT rgba_zlib FROM images WHERE sha256=?', (digest,)).fetchone()
    inflate = zlib.decompressobj()
    try:
        pixels = inflate.decompress(payload, FILE_LIMIT + 1)
    except (TypeError, zlib.error) as error:
        raise ValueError(f'{worker}: corrupt image {digest}: {error}') from None
    require(len(pixels) <= FILE_LIMIT, f'{worker}: oversized image {digest}')
    require(inflate.eof and not inflate.unused_data, f'{worker}: corrupt image {digest}: truncated or trailing bytes')
    actual = sha256_bytes(pixels)
    require(actual == digest, f'{worker}: corrupt image {digest}: pixels hash to {actual}')
    return pixels


def frame_captures(where, step, lengths, streams):
    """Validate one frame's four retained streams against the normalized schedule step and their own dimensions.

    Repeats with identical metadata share one parse and one schedule check."""
    parsed, norms = {}, []
    for side, (text, digest) in zip(CAPTURE_LABELS, streams):
        require(isinstance(text, str), f'{where}/{side}: metadata is not text')
        norm = parsed.get(text)
        if norm is None:
            try:
                norm = _frame(json.loads(text, object_pairs_hook=_pairs, parse_constant=_reject))
            except (RecursionError, TypeError, ValueError) as error:
                raise ValueError(f'{where}/{side}: invalid metadata: {error}') from None
            problems = '; '.join(_schedule_errors(norm, step, side))
            require(not problems, f'{where}: {problems}')
            parsed[text] = norm
        try:
            _check_size(norm, lengths[digest])
        except ValueError as error:
            raise ValueError(f'{where}/{side}: {error}') from None
        norms.append(norm)
    return norms


def collect(db, raw, task, code):
    """Bind a successful worker's verdicts to the captures, images and schedules it retained, then copy them into the report."""
    worker, suite, expected, _ = task
    folder = evidence_folder(raw)
    build, = db.execute('SELECT reference,tango,color,compositor,seed FROM build')
    (run_id, *run), = raw.execute('''SELECT run_id,reference_sha256,tango_sha256,color_mode,capture_mode,random_seed,status,exit_code
                                      FROM orchestrator_runs''')
    require(tuple(run) == (*build, 'failed' if code else 'passed', code), f'{worker}: mixed binaries, settings or exit status')
    cases = raw.execute('''SELECT case_id,frame_count,c.origami_sha256,i.preview_sha256,schedule_sha256,status,
                                  json_repeatable,rgba_repeatable,repeatable,tango_json_repeatable,tango_rgba_repeatable,
                                  tango_repeatable,parity,parity_status,schedule_path,i.origami_sha256
                           FROM orchestrator_cases c JOIN orchestrator_inputs i USING(run_id,stem)''').fetchall()
    require({name: count for name, count, *_ in cases} == expected, f'{worker}: wrong projects or schedule lengths')
    # Every plan case is one document under its own stem, so case, stem and input line up one to one within the run.
    require(set(raw.execute('SELECT run_id,case_id,stem FROM orchestrator_cases')) == {(run_id, name, name) for name in expected}
            and set(raw.execute('SELECT run_id,stem FROM orchestrator_inputs')) == {(run_id, name) for name in expected},
            f'{worker}: inconsistent provenance: cases or inputs outside run {run_id}')
    comparisons = raw.execute(COMPARISONS).fetchall()
    compared = {name: row for name, *row in comparisons}
    require(len(comparisons) == len(compared) and compared.keys() == expected.keys(),
            f'{worker}: comparisons outside the expected projects')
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
    # Remember measurements, not the decoded movie. Only a new pair needs a pixel scan.
    lengths, measurements = {}, {}
    for (name, count, source, preview, schedule, status, *repeats, parity, parity_status, schedule_path, input_source) in cases:
        where = f'{worker}/{name}'
        safe = safe_name(name)
        record = compared[name]
        # run.py lays a case out as <destination>/schedules/<safe>.json and <destination>/.work/<run>-<safe>/inv/<side>/out.
        plan = Path(schedule_path) if isinstance(schedule_path, str) else None
        require(plan is not None and plan.is_absolute() and plan.parts[-2:] == ('schedules', f'{safe}.json')
                and record[:3] == [schedule_path, *(str(plan.parent.parent / '.work' / f'{run_id}-{safe}' / 'inv' / side / 'out')
                                                    for side in ('ref1', 'tango'))]
                and source == input_source,
                f'{where}: inconsistent provenance')
        steps = local_schedule(folder, name, schedule, where)
        require(len(steps) == count, f'{where}: schedule has {len(steps)} frames, not {count}')
        n = events = pixel_frames = 0
        ref_json = ref_rgba = tango_json = tango_rgba = True
        different = unavailable = False
        for (frame, same, recorded_status, equal, pixels, worst, *recorded,
             left, image, left2, image2, right, tango_image, right2, tango_image2) in raw.execute(FRAMES, (name,)):
            require(frame == n and n < count, f'{where}: missing frame {n}')
            at = f'{where}/{frame}'
            pair = image, tango_image
            decoded = {}
            for digest in dict.fromkeys((image, tango_image, image2, tango_image2)):
                if digest not in lengths or (digest in pair and image != tango_image and pair not in measurements):
                    data = image_bytes(raw, worker, digest)
                    lengths[digest] = len(data)
                    if digest in pair:
                        decoded[digest] = data
                    del data
            ref, _, tango, _ = frame_captures(at, steps[frame], lengths, ((left, image), (left2, image2),
                                                                           (right, tango_image), (right2, tango_image2)))
            observed = set(ref['unavailable']) | set(tango['unavailable'])
            require(recorded == [1, 1, ref['width'], ref['height'], tango['width'], tango['height'],
                                 lengths[image], lengths[tango_image], ref['dt'], tango['dt'],
                                 *(len(side[field]) for field in ('layers', 'ports', 'gestures', 'animations') for side in (ref, tango)),
                                 int(bool(observed)), None],
                    f'{at}: frame metrics do not match the retained captures')
            sized = (ref['width'], ref['height']) == (tango['width'], tango['height'])
            changed = image != tango_image or observation_mismatch(ref, tango) is not None
            expected_status = 'different' if changed else 'unavailable' if observed else 'exact'
            require(recorded_status == expected_status and same == int(expected_status == 'exact'),
                    f'{at}: frame status {recorded_status!r} does not match the retained captures ({expected_status})')
            if sized:
                if image == tango_image:
                    metrics = (1, 0, 0)
                else:
                    if pair not in measurements:
                        diff = _pixels(decoded[image], decoded[tango_image], ref['width'], ref['height'])
                        measurements[pair] = (0, diff['pixel_mismatch_count'], diff['worst_error'])
                    metrics = measurements[pair]
                    pixel_frames += 1
                require((equal, pixels, worst) == metrics, f'{at}: pixel metrics do not match the retained images')
            else:
                # compare.py never compares pixels of differently sized images.
                require(equal is None and pixels is None and worst is None, f'{at}: pixel metrics for images of different sizes')
            r_ok = int(left == left2 and image == image2)
            t_ok = int(right == right2 and tango_image == tango_image2)
            ref_json, ref_rgba = ref_json and left == left2, ref_rgba and image == image2
            tango_json, tango_rgba = tango_json and right == right2, tango_rgba and tango_image == tango_image2
            different = different or recorded_status == 'different'
            unavailable = unavailable or bool(observed)
            events += len(ref['events'])
            key = suite, name, frame
            db.execute('INSERT INTO samples VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
                       (*key, sha256_bytes(left.encode()), image, r_ok, t_ok, same and r_ok and t_ok,
                        pixels, worst, sha256_bytes(right.encode()), tango_image))
            if not same:
                issues = differences(ref, tango)
                db.executemany('INSERT INTO issues VALUES(?,?,?,?,?)', ((*key, *issue) for issue in issues))
            n += 1
        flags = [int(value) for value in (ref_json, ref_rgba, ref_json and ref_rgba, tango_json, tango_rgba, tango_json and tango_rgba)]
        require(n == count and repeats == flags, f'{where}: incomplete or inconsistent repeats')
        compared_status = 'different' if different else 'unavailable' if unavailable else 'exact'
        require(record[3:] == [0, compared_status, int(compared_status == 'exact'), int(unavailable), count, count, count, count,
                               pixel_frames, None],
                f'{where}: comparison record does not match the retained frames')
        # run.py's case verdict: either side unrepeatable first, then unavailable, then any difference.
        outcome = ('nonrepeatable' if not (flags[2] and flags[5]) else 'unavailable' if compared_status == 'unavailable'
                   else 'mismatch' if compared_status == 'different' else 'pass')
        require((status, parity, parity_status) == (outcome, int(outcome == 'pass'), compared_status), f'{where}: inconsistent status')
        db.execute('INSERT INTO projects VALUES(?,?,?,?,?,?,?,?,?)', (suite, name, source, preview, schedule, count, events, worker, status))
    # The frame join above already required every expected primary key on all four sides.
    total, = raw.execute('SELECT count(*) FROM captures').fetchone()
    require(total == len(CAPTURE_LABELS) * sum(expected.values()),
            f'{worker}: captures outside the expected projects, sides or frames')
    total, = raw.execute('SELECT count(*) FROM frames').fetchone()
    require(total == sum(expected.values()), f'{worker}: frame records outside the expected projects or frames')
    require(bool(code) == any(row[5] != 'pass' for row in cases), f'{worker}: inconsistent verdict')


def evidence_digest(path):
    """Hash a worker database SQLite reads from this one file: rollback-journal format and no sidecars."""
    check_real(path, 'worker evidence')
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
    for worker, name, schedule in report.execute('SELECT worker,name,schedule FROM projects'):
        checked_schedule_path(folder / worker, name, schedule, f'{worker}/{name}')


def check_report(path, rules, expected=None):
    digest = evidence_digest(path)
    with closing(sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)) as old:
        require(old.execute('SELECT comparator FROM build').fetchall() == [(rules,)],
                'incompatible baseline: comparison rules changed; rerun with --initial')
        seal = path.with_suffix('.sha256')
        check_real(seal, 'report digest')
        require(digest == seal.read_text().strip(),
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
