"""Exercise the signed candidates in a disposable Applications folder, without launching them."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
staged = root / 'AI Illuminati.update.app'
with tempfile.TemporaryDirectory(prefix='ai-companion-') as temp:
    folder = Path(temp).resolve() / 'Applications'
    folder.mkdir()
    app = folder / 'AI Illuminati.app'
    shutil.copytree(staged, app, symlinks=True)
    resources = app / 'Contents/Resources'
    plan = json.loads((resources / 'companion.json').read_text())
    assert plan.get('digest'), plan

    def run(action):
        return subprocess.check_output(['/usr/bin/python3', '-IB', str(resources / 'companion.py'),
                                        action, str(root), str(app)], text=True).strip()

    assert run('check') == 'pending'
    assert run('install') == 'installed'
    assert run('check') == 'current'
    assert run('install') == 'current'
    assert run('apply') == 'current'
    for bundle in (app, folder / 'Eye of Providence.app'):
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--deep', str(bundle)], check=True)
    print('PASS: signed companion installation, identity, no-op and repair check in a disposable folder')
