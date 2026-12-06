# run_log.py (run_mode2 stage 6): a run's line from its test folder, the newest-KEEP limit, and the report's
# flaky, failure and slow-test sections. Every log is a temp file (AI_ILLUMINATI_TEST_RUNS), never the real one.
import contextlib, io, json, os, shutil, subprocess, sys, tempfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_log

tmp = Path(tempfile.mkdtemp(prefix='ai-run-log.'))
os.environ['AI_ILLUMINATI_TEST_RUNS'] = str(tmp / 'runs.jsonl')
os.environ.pop('AI_ILLUMINATI_TEST_ONLY', None)


def run(*argv):
    text = io.StringIO()
    with contextlib.redirect_stdout(text):
        run_log.main(list(argv))
    return text.getvalue()


def entries():
    return [json.loads(line) for line in (tmp / 'runs.jsonl').read_text().splitlines()]


def folder(name, shards):
    d = tmp / name
    d.mkdir()
    (d / 'times.tsv').write_text('stage\t1\tModule guards\t3.0\npart\t6\ttest_workspace_mcp.py\t90.5\npart\t\tAIChat contract\t20.0\n')
    for k, text in shards.items():
        (d / f'app-tests-{k}.log').write_text(text)
    (d / 'load-start.json').write_text(json.dumps({'load1': 2.0}))
    return d


# A passing run: stage and part times, each test's time and shard, the load at both ends.
d = folder('pass', {1: 'PASS: setup\n▶ testA\n  testA: 1.5 s\n▶ testB\n  testB: 50.7 s\n', 2: '▶ testC\n  testC: 2.0 s\n'})
assert 'run log:' in run('record', str(d), '--rc', '0', '--secs', '330.0', '--jobs', '4', '--select', '0')
r = entries()[-1]
assert r['kind'] == 'run' and r['result'] == 'pass' and r['mode'] == 'full' and r['jobs'] == 4 and r['secs'] == 330.0, r
assert r['stages'] == {'1': {'name': 'Module guards', 'secs': 3.0}}, r['stages']
assert {'stage': '6', 'name': 'test_workspace_mcp.py', 'secs': 90.5} in r['parts'] and len(r['parts']) == 2, r['parts']
assert sorted((t['name'], t['shard'], t['secs'], t['result']) for t in r['tests']) == \
    [('testA', '1', 1.5, 'pass'), ('testB', '1', 50.7, 'pass'), ('testC', '2', 2.0, 'pass')], r['tests']
assert r['load_start'] == {'load1': 2.0} and 'load1' in r['load_end'] and r['failed_tests'] == [] and r['code'], r

# A crash in shard 2: its open test failed, shard 1's open test was only stopped, the failing stage keeps its time.
d = folder('fail', {1: '▶ testA\n  testA: 1.4 s\n▶ testB\n', 2: '▶ testC\n'})
run('record', str(d), '--rc', '133', '--secs', '200', '--stage', '[9/12] Run app tests', '--stage-secs', '150.0',
    '--jobs', '2', '--failed-shard', '2')
r = entries()[-1]
assert r['result'] == 'fail' and r['failed_tests'] == ['testC'] and r['failed_stage'].startswith('[9/'), r
assert r['stages']['9'] == {'name': '[9/12] Run app tests', 'secs': 150.0, 'failed': True}, r['stages']
assert {(t['name'], t['result']) for t in r['tests']} == {('testA', 'pass'), ('testB', 'stopped'), ('testC', 'fail')}, r['tests']
# A failed shard with no test open failed outside runTest; one program (no shards) fails in stage 9 by itself.
d = folder('outside', {})
(d / 'app-tests.log').write_text('PASS: setup\n')
run('record', str(d), '--rc', '133', '--secs', '20', '--stage', '[9/12] Run app tests', '--jobs', '1')
assert entries()[-1]['failed_tests'] == ['(outside runTest)'], entries()[-1]
# Modes: --affected, a hand-named AI_ILLUMINATI_TEST_ONLY, --modules; Ctrl-C is "stopped".
d = folder('modes', {})
run('record', str(d), '--rc', '0', '--select', '1', '--args=--affected x.swift')
os.environ['AI_ILLUMINATI_TEST_ONLY'] = 'testA'
run('record', str(d), '--rc', '130', '--args', '')
del os.environ['AI_ILLUMINATI_TEST_ONLY']
run('record', str(d), '--rc', '0', '--args=--modules')
assert [(e['mode'], e['result']) for e in entries()[-3:]] == [('affected', 'pass'), ('only', 'stopped'), ('modules', 'pass')]
# TERM in stage 9: the open tests were stopped, not failed, even in the shard the stop reported.
d = folder('term', {1: '▶ testD\n'})
run('record', str(d), '--rc', '143', '--stage', '[9/12] Run app tests', '--stage-secs', '5', '--jobs', '2', '--failed-shard', '1')
r = entries()[-1]
assert r['result'] == 'stopped' and r['failed_tests'] == [] and r['failed_stage'] == '' and r['tests'][0]['result'] == 'stopped', r
assert r['stages']['9'] == {'name': '[9/12] Run app tests', 'secs': 5.0, 'stopped': True}, r['stages']

# The report: the same code failed testC and then passed it (flaky), an AI's note, failures per test, slow tests.
d = folder('again', {1: '▶ testC\n  testC: 2.1 s\n'})
run('record', str(d), '--rc', '0', '--secs', '320', '--jobs', '1')
run('flaky', 'testC', '--why', 'crashed once under load')
assert entries()[-1]['kind'] == 'flaky-note' and entries()[-1]['test'] == 'testC'
text = run('report')
assert 'full: 5 runs, 2 passed, 2 failed, 1 stopped' in text, text
assert 'testB' in text.split('Slowest app tests')[1].split('\n')[2], text   # the slowest first
flaky = text.split('Flaky')[1].split('\n\n')[0]
assert 'testC' in flaky and '(outside runTest)' not in flaky, flaky
assert 'crashed once under load' in flaky and 'testD' not in flaky, flaky
assert 'Failures per test' in text and 'test_workspace_mcp.py' in text and 'needs 6 passing full runs' in text, text
# Passed first, failed later with the same code: flaky too.
run('record', str(folder('passE', {1: '▶ testE\n  testE: 1.0 s\n'})), '--rc', '0', '--jobs', '1')
run('record', str(folder('failE', {1: '▶ testE\n'})), '--rc', '133', '--stage', '[9/12] Run app tests', '--jobs', '2', '--failed-shard', '1')
assert 'testE' in run('report').split('Flaky')[1].split('\n\n')[0]

# Grown: a stage and a test that got slower over the passing full runs.
for i in range(6):
    d = folder(f'grow{i}', {1: f'▶ testA\n  testA: {1.0 if i < 3 else 9.0} s\n'})
    (d / 'times.tsv').write_text(f'stage\t9\tRun app tests\t{150 if i < 3 else 190}\n')
    run('record', str(d), '--rc', '0', '--secs', '330', '--jobs', '1')
run_log.append({'kind': 'flaky-note', 'time': '2000-01-01T00:00:00+00:00', 'test': 'testOld', 'why': 'old'})
# A failed run's slow test is not growth.
run('record', str(folder('slowfail', {1: '▶ testF\n  testF: 1.0 s\n▶ testG\n'})), '--rc', '133', '--stage', '[9/12] Run app tests',
    '--jobs', '2', '--failed-shard', '1')
text = run('report', '--last', '7')
grown = text.split('Grown')[1].split('\n\n')[0]
assert '[9] Run app tests' in grown and 'testA' in grown, grown
assert 'testOld' not in text, text   # --last also limits the AI notes to its runs' time

# The code hash reads new (untracked) files' contents; git runs in the script's repository from any folder.
repo = tmp / 'repo'
repo.mkdir()
subprocess.run(['git', 'init', '-q', str(repo)], check=True)
subprocess.run(['git', '-C', str(repo), '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '--allow-empty', '-m', 'x'], check=True)
run_log.REPO, cwd = repo, os.getcwd()
os.chdir(tmp)
(repo / 'new.swift').write_text('a')
first = run_log.git_state()
(repo / 'new.swift').write_text('b')
second = run_log.git_state()
assert first['head'] and first['dirty'] and first['code'] != second['code'], (first, second)
os.chdir(cwd)

# MLX is a python running "-m mlx_lm server": found by its arguments; the top list names programs.
ps = {'pid=,args=': '  1 /v/bin/python3.12 -m mlx_lm server --port 8080\n  2 /bin/zsh -f\n',
      'pid=,pcpu=,rss=,comm=': '  1 50.0 2097152 /v/bin/python3.12\n  2 1.0 1024 /bin/zsh\n'}
real_out = run_log.out
run_log.out = lambda *cmd: ps.get(cmd[-1], '') if cmd[0] == 'ps' else ''
now = run_log.load()
run_log.out = real_out
assert now['models_mb'] == 2048 and now['top_cpu'][0] == '50% python3.12', now

# Stage 9 under memory pressure: 2 shards when macOS says warn or swap grew since the start; local models only said.
calm = {'pressure': 1, 'swap_mb': 100, 'models_mb': 0}
assert run_log.shards(4, calm, calm) == (4, []), run_log.shards(4, calm, calm)
jobs, notes = run_log.shards(4, calm, dict(calm, pressure=2))
assert jobs == 2 and 'warn' in notes[0], notes
jobs, notes = run_log.shards(4, calm, dict(calm, swap_mb=1200))
assert jobs == 2 and 'swap grew 1100 MB' in notes[0], notes
assert run_log.shards(4, {}, dict(calm, swap_mb=5000)) == (4, []), 'no start reading: no swap comparison'
assert run_log.shards(2, calm, dict(calm, pressure=4)) == (2, []), 'two or fewer stay'
jobs, notes = run_log.shards(4, calm, dict(calm, models_mb=8192))
assert jobs == 4 and notes == ['WARN: local models hold 8.0 GB; timing tests may be slower (unload them in the app to free memory)'], notes

# Only the newest KEEP lines stay.
run_log.KEEP = 5
run('flaky', 'testZ')
assert len(entries()) == 5 and entries()[-1]['test'] == 'testZ'
shutil.rmtree(tmp)
print('PASS: run log records each run and its report finds slow, grown, failed and flaky tests')
