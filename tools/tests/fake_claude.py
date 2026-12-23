"""A fake `claude` for Eye's cloud step (tools/tests/eye.swift testEyeCloudCLI), in place of the real CLI through
Answerer.toolForTests. Usage: fake_claude.py <dir> <claude arguments...>.

<dir>/scenario.json is a list, one entry per call in order (the last one repeats): {"reply": text, "end": "finish" |
"hang", "pause": seconds before answering}. Each call leaves <dir>/calls/<n>.json: its arguments, the prompt, how many
pictures came, the account folder and home it was given, its working folder and the Eye picture files there with their
modes (EyeCloud writes them before the call and removes them after). It never reads or writes anything else.
"""
import glob, json, os, stat, sys, time

D, args = sys.argv[1], sys.argv[2:]
if '--input-format' in args:
    first = json.loads(sys.stdin.readline())
    while first.get('type') == 'control_request': first = json.loads(sys.stdin.readline())
    blocks = first['message']['content']
else:
    blocks = [{'type': 'text', 'text': sys.stdin.read()}]
prompt = ''.join(b.get('text', '') for b in blocks if b.get('type') == 'text')
pictures = [b for b in blocks if b.get('type') == 'image']

calls = os.path.join(D, 'calls')
os.makedirs(calls, exist_ok=True)
n = len(os.listdir(calls))
scenario = json.load(open(os.path.join(D, 'scenario.json')))
step = scenario[min(n, len(scenario) - 1)]

def mode(path): return oct(stat.S_IMODE(os.stat(path).st_mode))
files = [{'path': p, 'mode': mode(p), 'folder_mode': mode(os.path.dirname(p))}
         for p in sorted(glob.glob(os.path.join(os.getcwd(), 'eye-*', 'screen.png')))]
log = {'args': args, 'prompt': prompt, 'pictures': len(pictures),
       'picture_types': [p.get('source', {}).get('media_type') for p in pictures],
       'config_dir': os.environ.get('CLAUDE_CONFIG_DIR'), 'home': os.environ.get('HOME'), 'cwd': os.getcwd(), 'files': files}
with open(os.path.join(calls, '%03d.json' % n), 'w') as f: json.dump(log, f)

time.sleep(step.get('pause', 0))
if step.get('end') == 'hang':
    time.sleep(120); sys.exit(1)
text = step.get('reply', '')
if 'stream-json' in args:
    print(json.dumps({'type': 'result', 'subtype': 'success', 'is_error': False, 'session_id': '', 'result': text}), flush=True)
elif '--output-format' in args:
    print(json.dumps({'type': 'result', 'is_error': False, 'session_id': '', 'result': text}), flush=True)
else:
    print(text, flush=True)
