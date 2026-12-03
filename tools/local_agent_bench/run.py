#!/usr/bin/env python3
"""Runs the same small coding TODOs through a coding agent and scores them.

Each task folder has task.json (prompt, check command, protected files) and repo/ (the starting files).
Every run copies repo/ into a fresh temp folder, starts the agent there, then runs the check.
A task passes only when the check exits 0 and no protected file (the tests) was changed.

  python3 -I tools/local_agent_bench/run.py --agent agents/hermes.json [--only 01,05] [--out DIR]

The agent file names a command; {prompt_file}, {prompt}, {workdir}, {check_json} (the task's check command as JSON) and
{context_tokens} (the task's context budget, 65536 unless task.json sets a smaller one to make the loop fold) are filled in, then $VARS from the environment. Nothing outside the
temp folders and --out is written; the agent's own home folder is set in the agent file (env).
"""
import argparse, hashlib, json, os, pathlib, shutil, subprocess, sys, tempfile, time

HERE = pathlib.Path(__file__).resolve().parent


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else None


def fill(value, slots):
    for key, text in slots.items(): value = value.replace('{' + key + '}', text)
    return value


def count_tools(log):
    """Tool calls in a stream-json log (Hermes) or our own JSONL; 0 when the format is unknown."""
    calls = 0
    for line in log.splitlines():
        try: event = json.loads(line)
        except ValueError: continue
        if not isinstance(event, dict): continue
        kind = str(event.get('type') or event.get('event') or '')
        if kind in ('tool_call', 'tool.call', 'tool_start', 'tool.started', 'tool_use'): calls += 1
    return calls


def run_task(task_dir, agent, out_dir, timeout):
    task = json.loads((task_dir / 'task.json').read_text())
    work = pathlib.Path(tempfile.mkdtemp(prefix='bench-' + task_dir.name + '-'))
    shutil.copytree(task_dir / 'repo', work, dirs_exist_ok=True)
    subprocess.run(['git', 'init', '-q'], cwd=work)
    subprocess.run(['git', 'add', '-A'], cwd=work)
    subprocess.run(['git', '-c', 'user.name=bench', '-c', 'user.email=bench@localhost', 'commit', '-qm', 'start'], cwd=work)
    before = {name: digest(work / name) for name in task.get('protected', [])}
    prompt = task['prompt']
    prompt_file = out_dir / (task_dir.name + '.prompt.txt')
    prompt_file.write_text(prompt)
    slots = {'prompt': prompt, 'prompt_file': str(prompt_file), 'workdir': str(work), 'check_json': json.dumps(task['check']),
             'context_tokens': str(task.get('context_tokens', 65536))}
    command = [os.path.expandvars(fill(part, slots)) for part in agent['command']]
    env = dict(os.environ, **{key: os.path.expandvars(fill(value, slots)) for key, value in agent.get('env', {}).items()})
    start = time.time()
    try:
        done = subprocess.run(command, cwd=work, env=env, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        log, code, timed_out = done.stdout + '\n--- stderr ---\n' + done.stderr, done.returncode, False
    except subprocess.TimeoutExpired as error:
        log = (error.stdout or b'').decode(errors='replace') if isinstance(error.stdout, bytes) else (error.stdout or '')
        code, timed_out = None, True
    seconds = round(time.time() - start, 1)
    check = subprocess.run(task['check'], cwd=work, capture_output=True, text=True, timeout=300)
    changed = [name for name, value in before.items() if digest(work / name) != value]
    diff = subprocess.run(['git', 'diff', '--stat'], cwd=work, capture_output=True, text=True).stdout
    (out_dir / (task_dir.name + '.log')).write_text(log)
    (out_dir / (task_dir.name + '.diff')).write_text(subprocess.run(['git', 'diff'], cwd=work, capture_output=True, text=True).stdout)
    folds = sum(1 for line in log.splitlines() if line.startswith('{"text":"folded') or '"type":"compacted"' in line)
    result = {'task': task_dir.name, 'passed': check.returncode == 0 and not changed, 'check_exit': check.returncode,
              'tests_changed': changed, 'agent_exit': code, 'timed_out': timed_out, 'seconds': seconds,
              'tool_calls': count_tools(log), 'compactions': folds, 'diff_stat': diff.strip().splitlines()[-1:] or []}
    shutil.rmtree(work, ignore_errors=True)
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--agent', required=True, help='agent JSON file (command, env)')
    parser.add_argument('--only', default='', help='comma-separated task number prefixes, e.g. 01,05')
    parser.add_argument('--out', default='', help='result folder (default: a new temp folder)')
    parser.add_argument('--timeout', type=int, default=900, help='seconds per task')
    args = parser.parse_args()
    agent = json.loads(pathlib.Path(args.agent).read_text())
    out_dir = pathlib.Path(args.out or tempfile.mkdtemp(prefix='bench-results-'))
    out_dir.mkdir(parents=True, exist_ok=True)
    wanted = [p for p in args.only.split(',') if p]
    tasks = sorted(d for d in (HERE / 'tasks').iterdir() if (d / 'task.json').exists() and (not wanted or d.name.split('-')[0] in wanted))
    results = []
    for task_dir in tasks:
        result = run_task(task_dir, agent, out_dir, args.timeout)
        results.append(result)
        print(('PASS ' if result['passed'] else 'FAIL ') + json.dumps(result, ensure_ascii=False), flush=True)
    summary = {'agent': agent.get('name', args.agent), 'passed': sum(r['passed'] for r in results), 'total': len(results),
               'seconds': round(sum(r['seconds'] for r in results), 1), 'results': results}
    (out_dir / 'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=1))
    print(f"{summary['agent']}: {summary['passed']}/{summary['total']} passed, {summary['seconds']} s, results in {out_dir}")


if __name__ == '__main__':
    sys.exit(main())
