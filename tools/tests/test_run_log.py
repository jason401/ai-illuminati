# run_log.py (run_mode2 stage 6): a run's line from its test folder, the newest-KEEP limit, and the report's
# flaky, failure and slow-test sections. Every log is a temp file (AI_ILLUMINATI_TEST_RUNS), never the real one.
import contextlib, io, json, os, shutil, sys, tempfile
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

# The report: the same code failed testC and then passed it (flaky), an AI's note, failures per test, slow tests.
d = folder('again', {1: '▶ testC\n  testC: 2.1 s\n'})
run('record', str(d), '--rc', '0', '--secs', '320', '--jobs', '1')
run('flaky', 'testC', '--why', 'crashed once under load')
assert entries()[-1]['kind'] == 'flaky-note' and entries()[-1]['test'] == 'testC'
text = run('report')
assert 'full: 4 runs, 2 passed, 2 failed, 0 stopped' in text, text
assert 'testB' in text.split('Slowest app tests')[1].split('\n')[2], text   # the slowest first
flaky = text.split('Flaky')[1].split('\n\n')[0]
assert 'testC' in flaky and '(outside runTest)' not in flaky, flaky
assert 'Failures per test' in text and 'test_workspace_mcp.py' in text and 'needs 6 passing full runs' in text, text

# Grown: a stage and a test that got slower over the passing full runs.
for i in range(6):
    d = folder(f'grow{i}', {1: f'▶ testA\n  testA: {1.0 if i < 3 else 9.0} s\n'})
    (d / 'times.tsv').write_text(f'stage\t9\tRun app tests\t{150 if i < 3 else 190}\n')
    run('record', str(d), '--rc', '0', '--secs', '330', '--jobs', '1')
grown = run('report', '--last', '6').split('Grown')[1].split('\n\n')[0]
assert '[9] Run app tests' in grown and 'testA' in grown, grown

# Only the newest KEEP lines stay.
run_log.KEEP = 5
run('flaky', 'testZ')
assert len(entries()) == 5 and entries()[-1]['test'] == 'testZ'
shutil.rmtree(tmp)
print('PASS: run log records each run and its report finds slow, grown, failed and flaky tests')
