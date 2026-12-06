#!/usr/bin/env python3
"""The test run log: one JSON line per run_mode2.sh run, and a report that reads them back.

  python3 tools/tests/run_log.py [report] [--last N]   slow, growing and flaky tests, failures and load
  python3 tools/tests/run_log.py flaky <test> [--why …] an AI's "flaky suspect" note, shown in the report
  record <test dir> …, load                             run_mode2.sh's own calls

The log is ~/Library/Logs/AI Illuminati/test-runs/runs.jsonl (beside test-failures, never the app's data folders),
or the file AI_ILLUMINATI_TEST_RUNS names. The newest KEEP lines stay. Recording never fails a run: run_mode2.sh
ignores this script's exit code.
"""
import argparse, datetime, fcntl, hashlib, json, os, re, statistics, subprocess, sys
from pathlib import Path

KEEP = 500


def log_path():
    named = os.environ.get('AI_ILLUMINATI_TEST_RUNS')
    return Path(named) if named else Path.home() / 'Library/Logs/AI Illuminati/test-runs/runs.jsonl'


def out(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return ''


def number(text):
    try:
        return float(text)
    except (TypeError, ValueError):
        return None


def load():
    """The machine's load now: what else was running when a test was slow or failed."""
    avg = re.findall(r'[\d.]+', out('sysctl', '-n', 'vm.loadavg'))
    swap = re.search(r'used = ([\d.]+)M', out('sysctl', 'vm.swapusage'))
    procs = [line.split(None, 2) for line in out('ps', '-Axo', 'pcpu=,rss=,comm=').splitlines()]
    procs = [(number(p[0]) or 0, (number(p[1]) or 0) / 1024, os.path.basename(p[2])) for p in procs if len(p) == 3]
    models = [p for p in procs if re.search(r'ollama|mlx', p[2], re.I)]
    return {'load1': number(avg[0]) if avg else None,
            'free_pct': number(out('sysctl', '-n', 'kern.memorystatus_level').strip()),   # the "System-wide memory free percentage"
            'swap_mb': number(swap.group(1)) if swap else None,
            'models_mb': round(sum(p[1] for p in models)),   # Ollama and MLX processes' memory
            'top_cpu': [f'{p[0]:.0f}% {p[2]}' for p in sorted(procs, reverse=True)[:5]]}


def read_times(folder):
    stages, parts = {}, []
    path = folder / 'times.tsv'
    for line in path.read_text().splitlines() if path.exists() else []:
        kind, stage, name, secs = (line.split('\t') + ['', '', ''])[:4]
        if kind == 'stage':
            stages[stage] = {'name': name, 'secs': number(secs)}
        elif kind == 'part':
            parts.append({'stage': stage, 'name': name, 'secs': number(secs)})
    return stages, parts


START, END = re.compile(r'^▶ (\S+)$'), re.compile(r'^  (\S+): ([\d.]+) s$')


def read_tests(folder, failed_shard, app_failed):
    """Each app test from stage 9's logs (mode2.swift prints "▶ name" before and "  name: x.x s" after). A test
    started but not ended failed in the shard that failed (expect crashes the program); in the others it was
    stopped. A failed shard with no test open failed in the checks outside runTest."""
    tests, failed = [], []
    for log in sorted(folder.glob('app-tests*.log')):
        shard = log.stem[len('app-tests-'):] or '1'
        is_failed = shard == failed_shard or (log.stem == 'app-tests' and app_failed)
        open_name = None
        for line in log.read_text(errors='replace').splitlines():
            if m := START.match(line):
                open_name = m.group(1)
            elif (m := END.match(line)) and m.group(1) == open_name:
                tests.append({'name': open_name, 'shard': shard, 'secs': number(m.group(2)), 'result': 'pass'})
                open_name = None
        if open_name:
            tests.append({'name': open_name, 'shard': shard, 'secs': None, 'result': 'fail' if is_failed else 'stopped'})
        if is_failed:
            failed.append(open_name or '(outside runTest)')
    return tests, failed


def git_state():
    """HEAD and a hash of the uncommitted changes: two runs with both equal ran the same code."""
    head = out('git', 'rev-parse', '--short=12', 'HEAD').strip()
    diff = out('git', 'diff', 'HEAD') + out('git', 'ls-files', '--others', '--exclude-standard')
    return {'head': head, 'branch': out('git', 'branch', '--show-current').strip(), 'dirty': bool(diff),
            'code': hashlib.sha1((head + diff).encode()).hexdigest()[:12]}


def append(entry, path=None):
    path = path or log_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, 'a+') as f:
        fcntl.flock(f, fcntl.LOCK_EX)   # two runs at once both keep their line
        f.seek(0)
        lines = f.read().splitlines()[-(KEEP - 1):] + [json.dumps(entry, ensure_ascii=False)]
        f.seek(0); f.truncate(); f.write('\n'.join(lines) + '\n')
    return path


def record(a):
    folder = Path(a.folder)
    stages, parts = read_times(folder)
    if a.stage and a.rc:   # the stage that failed never reached stage_end
        n = re.match(r'\[(\d+)/', a.stage)
        stages.setdefault(n.group(1) if n else '?', {'name': a.stage, 'secs': number(a.stage_secs), 'failed': True})
    tests, failed = read_tests(folder, a.failed_shard, bool(a.rc) and a.stage.startswith('[9/'))
    if a.select == '1':
        mode = 'affected'
    elif os.environ.get('AI_ILLUMINATI_TEST_ONLY'):
        mode = 'only'
    elif a.args.split()[:1] == ['--modules']:
        mode = 'modules'
    else:
        mode = 'full'
    try:
        start_load = json.loads((folder / 'load-start.json').read_text())
    except (OSError, ValueError):
        start_load = None
    now = datetime.datetime.now().astimezone()
    entry = {'kind': 'run', 'time': (now - datetime.timedelta(seconds=number(a.secs) or 0)).isoformat(timespec='seconds'),
             'result': 'pass' if a.rc == 0 else 'stopped' if a.rc in (130, 143) else 'fail', 'rc': a.rc,
             'secs': number(a.secs), 'mode': mode, 'args': a.args, 'jobs': int(a.jobs) if a.jobs.isdigit() else None,
             **git_state(), 'mac': out('sysctl', '-n', 'hw.model').strip(),
             'failed_stage': a.stage if a.rc else '', 'failed_tests': failed,
             'stages': stages, 'parts': parts, 'tests': tests,
             'load_start': start_load, 'load_end': load()}
    print(f'run log: {append(entry)}')


def flaky(a):
    entry = {'kind': 'flaky-note', 'time': datetime.datetime.now().astimezone().isoformat(timespec='seconds'),
             'test': a.test, 'why': a.why, **git_state()}
    print(f'run log: {append(entry)}')


# --- report ---

def q(values, p):
    values = sorted(v for v in values if v is not None)
    return values[min(len(values) - 1, int(p * len(values)))] if values else None


def f1(v):
    return '-' if v is None else f'{v:.1f}'


def table(rows, header):
    rows = [header] + [[str(c) for c in r] for r in rows]
    widths = [max(len(r[i]) for r in rows) for i in range(len(header))]
    for r in rows:
        print('  ' + '  '.join(c.ljust(w) if i == 0 else c.rjust(w) for i, (c, w) in enumerate(zip(r, widths))))


def grown(series, min_runs=6):
    """Oldest third vs newest third of each name's times: grew by over 25 % and over 2 s."""
    rows = []
    for name, values in series.items():
        values = [v for v in values if v is not None]
        if len(values) < min_runs:
            continue
        third = len(values) // 3
        old, new = statistics.median(values[:third]), statistics.median(values[-third:])
        if new > old * 1.25 and new - old > 2:
            rows.append((name, f1(old), f1(new), f'+{(new / old - 1) * 100:.0f}%' if old else 'new'))
    return sorted(rows, key=lambda r: -float(r[2]))


def report(a):
    path = log_path()
    lines = [json.loads(line) for line in path.read_text().splitlines() if line.strip()] if path.exists() else []
    runs = [r for r in lines if r.get('kind') == 'run'][-a.last:] if a.last else [r for r in lines if r.get('kind') == 'run']
    notes = [r for r in lines if r.get('kind') == 'flaky-note']
    if not runs:
        print(f'no runs in {path} yet'); return
    full = [r for r in runs if r['mode'] == 'full']
    passed = [r for r in full if r['result'] == 'pass']
    print(f'{len(runs)} runs from {runs[0]["time"][:16]} to {runs[-1]["time"][:16]} ({path})')
    for mode in ('full', 'affected', 'only', 'modules'):
        group = [r for r in runs if r['mode'] == mode]
        if group:
            counts = {k: sum(r['result'] == k for r in group) for k in ('pass', 'fail', 'stopped')}
            took = q([r['secs'] for r in group if r['result'] == 'pass'], .5)
            print(f'  {mode}: {len(group)} runs, {counts["pass"]} passed, {counts["fail"]} failed, {counts["stopped"]} stopped'
                  + (f'; passed in median {f1(took)} s' if took is not None else ''))

    if passed:
        print(f'\nStages of the {len(passed)} passing full runs (s; 10-12 run beside 8-9)')
        names = {}
        for r in passed:
            for n, s in r['stages'].items():
                names.setdefault(int(n) if n.isdigit() else 99, (s['name'], []))[1].append(s['secs'])
        table([(f'[{n}] {name}', f1(q(v, .5)), f1(q(v, .9))) for n, (name, v) in sorted(names.items())], ['stage', 'p50', 'p90'])
        parts = {}
        for r in passed:
            for p in r['parts']:
                parts.setdefault(p['name'], []).append(p['secs'])
        print('\nSlowest parts (s)')
        table(sorted(((n, f1(q(v, .5)), f1(q(v, .9))) for n, v in parts.items()), key=lambda r: -float(r[1]))[:a.top], ['part', 'p50', 'p90'])

    tests = {}
    for r in full:
        for t in r['tests']:
            if t['result'] == 'pass':
                tests.setdefault(t['name'], []).append(t['secs'])
    if tests:
        print(f'\nSlowest app tests in full runs (s; {len(tests)} tests)')
        table(sorted(((n, f1(q(v, .5)), f1(q(v, .9)), len(v)) for n, v in tests.items()), key=lambda r: -float(r[1]))[:a.top],
              ['test', 'p50', 'p90', 'runs'])

    series = {'total': [r['secs'] for r in passed]}
    for r in passed:
        for n, s in r['stages'].items():
            series.setdefault(f'[{n}] {s["name"]}', []).append(s['secs'])
    rows = grown(series) + grown(tests)
    print('\nGrown (oldest third vs newest third of the passing full runs, s)')
    if rows:
        table(rows, ['name', 'before', 'now', 'change'])
    else:
        print('  nothing grew over 25 % and 2 s' if len(passed) >= 6 else '  needs 6 passing full runs')

    failures = [r for r in runs if r['result'] == 'fail']
    if failures:
        print(f'\nFailed runs ({len(failures)})')
        table([(r['time'][5:16], r['mode'], r['head'] + ('+' if r['dirty'] else ''), r['failed_stage'][:40],
                ', '.join(r['failed_tests']) or '-', f1((r.get('load_end') or {}).get('load1'))) for r in failures[-a.top:]],
              ['time', 'mode', 'head', 'stage', 'test', 'load'])
        count = {}
        for r in failures:
            for t in r['failed_tests']:
                count[t] = count.get(t, 0) + 1
        if count:
            print('\nFailures per test (all modes)')
            table(sorted(((t, c) for t, c in count.items()), key=lambda r: -r[1]), ['test', 'failed'])

    # Flaky: the same code (HEAD and uncommitted changes) failed a test, then a later run passed it.
    failed_with, flaky_rows = {}, {}
    for r in runs:
        fails = failed_with.setdefault(r['code'], set())
        for t in r['tests']:
            if t['result'] == 'fail':
                fails.add(t['name'])
            elif t['result'] == 'pass' and t['name'] in fails:
                fails.discard(t['name']); flaky_rows[t['name']] = flaky_rows.get(t['name'], 0) + 1
    marked = {}
    for n in notes:
        marked[n['test']] = marked.get(n['test'], 0) + 1
    if flaky_rows or marked:
        print('\nFlaky (failed, then passed with the same code; and AI notes)')
        names = sorted(set(flaky_rows) | set(marked), key=lambda t: -(flaky_rows.get(t, 0) + marked.get(t, 0)))
        table([(t, flaky_rows.get(t, 0), marked.get(t, 0), sum(t in r['failed_tests'] for r in failures)) for t in names],
              ['test', 'passed later', 'noted', 'failed'])

    def loads(group, key):
        return f1(q([(r.get('load_end') or {}).get(key) for r in group], .5))
    if failures and passed:
        print('\nLoad at the end, median: failed vs passing full runs')
        table([(k, loads(failures, k), loads(passed, k)) for k in ('load1', 'free_pct', 'swap_mb', 'models_mb')],
              ['', 'failed', 'passed'])

    spread = []
    for r in passed:
        shards = {}
        for t in r['tests']:
            shards[t['shard']] = shards.get(t['shard'], 0) + (t['secs'] or 0)
        if len(shards) > 1:
            spread.append((max(shards.values()), min(shards.values())))
    if spread:
        print(f'\nStage 9 shards (sum of test times, s; {len(spread)} runs)')
        print(f'  slowest shard p50 {f1(q([s[0] for s in spread], .5))}, fastest {f1(q([s[1] for s in spread], .5))},'
              f' gap p50 {f1(q([s[0] - s[1] for s in spread], .5))}')
        floor = q([s[0] for s in spread], .5)
        big = [(n, q(v, .5)) for n, v in tests.items() if floor and q(v, .5) > floor / 4]
        if big:
            print('  tests over a quarter of the slowest shard: ' + ', '.join(f'{n} {f1(s)}' for n, s in sorted(big, key=lambda b: -b[1])))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command')
    rep = sub.add_parser('report'); rep.add_argument('--last', type=int); rep.add_argument('--top', type=int, default=15)
    rec = sub.add_parser('record'); rec.add_argument('folder')
    rec.add_argument('--rc', type=int, required=True)
    for name in ('secs', 'stage', 'stage-secs', 'args', 'select', 'jobs', 'failed-shard'):
        rec.add_argument('--' + name, default='')
    note = sub.add_parser('flaky'); note.add_argument('test'); note.add_argument('--why', default='')
    sub.add_parser('load')
    a = parser.parse_args(argv)
    if a.command == 'record':
        record(a)
    elif a.command == 'flaky':
        flaky(a)
    elif a.command == 'load':
        print(json.dumps(load()))
    else:
        report(a if a.command == 'report' else rep.parse_args([]))


if __name__ == '__main__':
    main()
