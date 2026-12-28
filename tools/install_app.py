#!/usr/bin/python3
"""Install a locally signed build. Runs detached; never reads account credentials."""
import argparse
import ctypes
import signal
import datetime
import fcntl
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time

# Seconds the new app has to acknowledge its start. An install started from the phone page waits longer: the new app
# acknowledges only once that page answers again (otherwise nobody away from the Mac could bring it back).
ACK_SECONDS, REMOTE_ACK_SECONDS = 60, 180


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()


def last_log_line(updates):
    try:
        with (updates / 'install.log').open('rb') as stream:
            stream.seek(0, os.SEEK_END)
            stream.seek(max(0, stream.tell() - 4096))
            lines = [line.strip() for line in stream.read().decode('utf-8', 'replace').splitlines() if line.strip()]
        return lines[-1][:160] if lines else ''
    except OSError:
        return ''


def atomic_json(path, value):
    path = Path(path)
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(value, indent=2))
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def info(app):
    with (Path(app) / 'Contents/Info.plist').open('rb') as stream:
        return plistlib.load(stream)


def requirement(app):
    result = subprocess.run(['/usr/bin/codesign', '-d', '-r-', str(app)],
                            capture_output=True, text=True, check=True)
    return next(line.split('designated => ', 1)[1]
                for line in (result.stdout + result.stderr).splitlines()
                if 'designated => ' in line)


def verify(app, expected, resources=True):
    if info(app).get('CFBundleIdentifier') != 'local.aiilluminati':
        raise ValueError('Unexpected bundle identifier')
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '-R', '=' + expected,
                    str(app)], check=True, capture_output=True)
    for resource in (['workspace_mcp.py', 'WorkspaceDocument', 'install_app.py', 'InstallBridge'] if resources else []):
        if not (Path(app) / 'Contents/Resources' / resource).is_file():
            raise ValueError('Missing bundled resource: ' + resource)


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def app_pids(app):
    """Read executable paths, not command-line substring matches."""
    library = ctypes.CDLL('/usr/lib/libproc.dylib')
    executable = str(Path(app) / 'Contents/MacOS/AIIlluminati')
    pids = subprocess.check_output(['/bin/ps', '-axo', 'pid='], text=True)
    found = []
    for value in pids.split():
        pid = int(value)
        buffer = ctypes.create_string_buffer(4096)
        if library.proc_pidpath(pid, buffer, len(buffer)) > 0:
            if os.fsdecode(buffer.value) == executable:
                found.append(pid)
    return found


def stop_app(app):
    # A hung candidate may ignore SIGTERM; nobody may be at the Mac to quit it, so it is killed before the restore.
    for sig, seconds in [(signal.SIGTERM, 10), (signal.SIGKILL, 5)]:
        for pid in app_pids(app):
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + seconds
        while app_pids(app):
            if time.monotonic() > deadline:
                break
            time.sleep(0.1)
        else:
            return
    raise RuntimeError('New app still running; backup preserved')


def recover(support):
    """Explicit repair after interrupted installation; never remove the previous build."""
    updates = support / 'updates'
    with (updates / 'install.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        journal = updates / 'transaction.json'
        record = json.loads(journal.read_text())
        target, current, work = (Path(record[key]) for key in ['target', 'current', 'work'])
        if work.parent != target.parent or not work.name.startswith('.ai-illuminati-install-'):
            raise ValueError('Invalid recovery path')
        if record['phase'] == 'complete':
            if work.exists():
                shutil.rmtree(work)
        elif record['phase'] != 'failed':
            if record['phase'] != 'prepared':
                stop_app(target)
            backup = work / 'previous.app'
            if backup.exists():
                if target.exists():
                    shutil.rmtree(target)
                os.replace(backup, target)
            record['phase'] = 'failed'
            record['detail'] = 'Recovered an interrupted installation'
            atomic_json(journal, record)
            if not app_pids(current):
                subprocess.run(['/usr/bin/open', '-n', str(current)], check=False, cwd='/')
        return record


def install_companion(staged, target):
    # Only read the plan and helper from the verified copy, after main startup.
    resources = target / 'Contents/Resources'
    receipt = resources / 'companion.json'
    if not receipt.is_file():
        return 'absent'
    result = subprocess.run(['/usr/bin/python3', '-IB', str(resources / 'companion.py'),
                             'install', str(staged.parent), str(target)], check=True,
                            stdout=subprocess.PIPE, text=True, timeout=45)
    status = result.stdout.strip()
    return status if status in ('current', 'installed', 'absent', 'running', 'foreign') else 'failed'


def install(staged, target, current, support, parent_pid, token, restore_login, quit_parent=False, remote=False):
    support.mkdir(parents=True, exist_ok=True, mode=0o700)
    updates = support / 'updates'
    updates.mkdir(exist_ok=True, mode=0o700)
    with (updates / 'install.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        journal = updates / 'transaction.json'
        if journal.exists():
            previous = json.loads(journal.read_text())
            if previous.get('phase') not in ['failed', 'complete']:
                raise RuntimeError('Interrupted installation found. Run install_app.py --recover first.')
        expected = requirement(current)
        # Pin to the running app's designated requirement, never just a valid signature.
        verify(current, expected, resources=False)
        verify(staged, expected)
        revision = info(staged)['AISourceRevision']
        previous_revision = info(current).get('AISourceRevision', 'legacy')
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.is_symlink():
            raise ValueError('Refusing symbolic link install target')
        if target.exists():
            verify(target, expected, resources=False)
        # Copy to the destination volume before asking the old process to quit.
        work = Path(tempfile.mkdtemp(prefix='.ai-illuminati-install-', dir=target.parent))
        os.chmod(work, 0o700)
        prepared, backup = work / target.name, work / 'previous.app'
        journal = updates / 'transaction.json'
        ready, ack = updates / (token + '.ready'), updates / (token + '.ack')
        had_target = target.exists()
        record = dict(token=token, target=str(target), current=str(current),
                      work=str(work), revision=revision, restoreLogin=restore_login,
                      parentPID=parent_pid, phase='prepared')
        if remote:
            record.update(remote=True, ackSeconds=REMOTE_ACK_SECONDS)
        replaced = False
        try:
            shutil.copytree(staged, prepared, symlinks=True)
            verify(prepared, expected)
            atomic_json(journal, record)
            ready.touch(mode=0o600)
            if quit_parent:
                subprocess.run([str(staged / 'Contents/Resources/InstallBridge'), str(parent_pid), str(current)], check=True)
            deadline = time.monotonic() + 90
            while alive(parent_pid):
                if time.monotonic() > deadline:
                    raise TimeoutError('Original app did not exit; no app was replaced')
                time.sleep(0.2)
            record['phase'] = 'swapping'
            atomic_json(journal, record)
            if had_target:
                os.replace(target, backup)
            os.replace(prepared, target)
            replaced = True
            record['phase'] = 'starting'
            atomic_json(journal, record)
            subprocess.run(['/usr/bin/open', '-n', str(target)], check=True, cwd='/')
            deadline = time.monotonic() + (REMOTE_ACK_SECONDS if remote else ACK_SECONDS)
            while not ack.exists():
                if time.monotonic() > deadline:
                    raise TimeoutError('New app did not acknowledge startup'
                                       + (' (phone page not reachable)' if remote else ''))
                time.sleep(0.2)
            # Only the expected bundle/revision writes this transaction-specific acknowledgement.
            confirmation = json.loads(ack.read_text())
            if confirmation.get('revision') != revision:
                raise ValueError('Wrong startup acknowledgement')
            record['phase'] = 'complete'
            atomic_json(journal, record)
            # Strings only: the app reads update.json as [String: String]. last* is kept by later checks.
            at = now()
            atomic_json(support / 'update.json', dict(status='updated', current=revision, previous=previous_revision, at=at,
                        lastResult='installed', lastRevision=revision, lastAt=at, lastRemote='1' if remote else '', lastLog=''))
            shutil.rmtree(work)
            journal.unlink()
        except Exception as error:
            # The new app can hang before it acknowledges. Identify by its exact executable
            # path before restoring the bundle; never overwrite a running candidate.
            if replaced:
                stop_app(target)
            rolled_back = replaced and backup.exists()
            if backup.exists():
                if target.exists():
                    shutil.rmtree(target)
                os.replace(backup, target)
            elif replaced and not had_target and target.exists():
                shutil.rmtree(target)
            record['phase'] = 'failed'
            record['detail'] = str(error)
            atomic_json(journal, record)
            # The app cancels before swapping when a chat or game starts; it records "waiting" itself.
            if not (isinstance(error, InterruptedError) and not replaced):
                at = now()
                atomic_json(support / 'update.json', dict(status='failed', detail=str(error), at=at,
                            lastResult='rolled-back' if rolled_back else 'failed', lastDetail=str(error),
                            lastRevision=revision, lastAt=at, lastRemote='1' if remote else '',
                            lastLog=last_log_line(updates)))
            if not alive(parent_pid):
                subprocess.run(['/usr/bin/open', '-n', str(current)], cwd='/', check=False)
            if work.exists() and not backup.exists():
                shutil.rmtree(work)
            raise
        finally:
            ready.unlink(missing_ok=True)
            ack.unlink(missing_ok=True)

        # A companion failure must never enter the main app rollback path.
        try:
            result = install_companion(staged, target)
        except Exception as error:
            print('Companion installation failed:', error, flush=True)
            result = 'failed'
        try:
            state = json.loads((support / 'update.json').read_text())
            if state.get('status') == 'updated' and state.get('current') == revision:
                state['lastCompanion'] = result
                if result == 'running':
                    state['lastCompanionRevision'] = revision
                atomic_json(support / 'update.json', state)
        except (OSError, ValueError) as error:
            print('Cannot save companion status:', error, flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--recover', action='store_true')
    import sys
    if '--recover' in sys.argv:
        parser.add_argument('--support', required=True)
        args = parser.parse_args()
        recover(Path(args.support).resolve())
        return
    for name in ['staged', 'target', 'current', 'support', 'token']:
        parser.add_argument('--' + name, required=True)
    parser.add_argument('--pid', type=int)
    parser.add_argument('--restore-login', action='store_true')
    parser.add_argument('--legacy', action='store_true')
    parser.add_argument('--remote', action='store_true')
    args = parser.parse_args()
    def cancelled(signum, frame):
        raise InterruptedError('Installation cancelled before completion')
    signal.signal(signal.SIGTERM, cancelled)
    if args.legacy:
        candidates = app_pids(Path(args.current).resolve())
        if len(candidates) != 1:
            raise RuntimeError('Expected exactly one legacy app at the update target')
        args.pid = candidates[0]
    if args.pid is None:
        parser.error('--pid is required without --legacy')
    install(Path(args.staged).resolve(), Path(args.target).absolute(), Path(args.current).resolve(),
            Path(args.support).resolve(), args.pid, args.token, args.restore_login, args.legacy, args.remote)


if __name__ == '__main__':
    main()
