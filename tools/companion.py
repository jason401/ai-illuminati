"""Optional, independently signed companion. Only the installer may replace it."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

SOURCE = Path('apps/eye-of-providence')
NAME = 'Eye of Providence.app'
IDENTIFIER = 'local.aiilluminati.eyeofprovidence'
EXECUTABLE = 'EyeOfProvidence'


def fingerprint(source):
    digest = hashlib.sha256()
    inputs = [source / 'tools/build.sh', source / 'tools/make_icon.swift',
              source / 'Resources/eye_keymap.json', *sorted((source / 'Sources').rglob('*.swift'))]
    for path in inputs:
        if path.resolve() != path.absolute() or not path.is_file():
            raise ValueError('Invalid companion input: ' + str(path))
        digest.update(os.fsencode(path.relative_to(source)) + b'\0')
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def signer(app):
    result = subprocess.run(['/usr/bin/codesign', '-d', '-r-', str(app)], check=True,
                            text=True, capture_output=True)
    match = re.search(r'(?m)^designated => identifier "local\.aiilluminati" and (?:anchor|certificate root =) H"([0-9a-fA-F]{40})"\s*$',
                      result.stdout + result.stderr)
    if not match:
        raise ValueError('Missing pinned signing identity')
    return match[1]


def verified_digest(app, identity):
    if app.is_symlink() or not re.fullmatch('[0-9a-fA-F]{40}', identity):
        raise ValueError('Invalid companion path or identity')
    requirement = f'=identifier "{IDENTIFIER}" and anchor H"{identity}"'
    subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', '-R', requirement, str(app)],
                   check=True, capture_output=True)
    with (app / 'Contents/Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    if info.get('CFBundleIdentifier') != IDENTIFIER or info.get('CFBundleExecutable') != EXECUTABLE:
        raise ValueError('Unexpected companion bundle')
    return info.get('EyeBuildInputs')


class ForeignTarget(ValueError):
    """Never replace an unverified app or a copy in another Applications folder."""


def current(target, identity, digest):
    if target.is_symlink():
        raise ForeignTarget('Refusing linked companion target')
    if not target.exists():
        locations = [Path('/Applications'), Path.home() / 'Applications']
        if target.parent in locations and any((folder / NAME).exists() for folder in locations if folder != target.parent):
            raise ForeignTarget('Companion already installed elsewhere')
        return False
    try:
        return verified_digest(target, identity) == digest
    except (ValueError, OSError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        raise ForeignTarget('Cannot verify existing companion') from error


def prepare(root, folder, identity, build):
    source = root / SOURCE
    if not source.exists() or int(platform.mac_ver()[0].split('.')[0]) < 14:
        return {}
    digest = fingerprint(source)
    plan = dict(digest=digest, identity=identity)
    # Older updaters do not tell the build whether the final destination is
    # /Applications or ~/Applications. Prepare a copy for either in that case.
    if folder is None or not current(folder / NAME, identity, digest):
        if not build:
            return dict(plan, pending=True)
        # Never use --install here. A stage must not quit, open or replace either app.
        subprocess.run(['/bin/zsh', str(source / 'tools/build.sh'), '--stage'], check=True,
                       env=dict(os.environ, EYE_BUILD_INPUTS=digest), timeout=480)
        if verified_digest(source / 'build' / NAME, identity) != digest:
            raise ValueError('Wrong companion build')
    return plan


def running(app):
    # Match the installed executable, not a process name shared by development copies.
    lib = ctypes.CDLL('/usr/lib/libproc.dylib')
    path = os.fsencode((app / 'Contents/MacOS' / EXECUTABLE).resolve())
    buffer = ctypes.create_string_buffer(4096)
    for pid in subprocess.check_output(['/bin/ps', '-axo', 'pid=']).split():
        if lib.proc_pidpath(int(pid), buffer, len(buffer)) > 0 and buffer.value == path:
            return True
    return False


def publish(prepared, target, replacing):
    # Both paths are on the destination volume. SWAP keeps the old bundle in the
    # temporary directory until success. EXCL refuses to overwrite a racing install.
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renamex_np(os.fsencode(prepared), os.fsencode(target), 0x2 if replacing else 0x4):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def apply(root, folder, plan):
    if not plan:
        return 'absent'
    if plan.get('foreign'):
        return 'foreign'
    if plan.get('failed'):
        return 'failed'
    target = folder / NAME
    identity, digest = plan['identity'], plan['digest']
    if current(target, identity, digest):
        return 'current'
    candidate = root / SOURCE / 'build' / NAME
    if candidate.is_symlink() or candidate.resolve() != candidate.absolute():
        raise ValueError('Refusing linked companion candidate')
    with tempfile.TemporaryDirectory(prefix='.companion-', dir=folder) as temporary:
        prepared = Path(temporary) / NAME
        shutil.copytree(candidate, prepared, symlinks=True)
        if verified_digest(prepared, identity) != digest:
            raise ValueError('Stale companion candidate')
        if current(target, identity, digest):
            return 'current'
        if running(target):
            return 'running'
        publish(prepared, target, target.exists())
    return 'installed'


def main():
    mode, root, app, *args = sys.argv[1:]
    root, app = Path(root).resolve(), Path(app).absolute()
    if mode == 'stage':
        resources = app / 'Contents/Resources'
        folder = Path(os.environ['AI_INSTALL_DIR']) if os.environ.get('AI_INSTALL_DIR') else None
        try:
            plan = prepare(root, folder, os.environ['AI_SIGNER'], True)
        except ForeignTarget:
            plan = {'foreign': True}
        except Exception as error:
            print('Eye of Providence build skipped:', error, file=sys.stderr)
            plan = {'failed': True}
        (resources / 'companion.json').write_text(json.dumps(plan))
    elif mode == 'install':
        receipt = app / 'Contents/Resources/companion.json'
        print(apply(root, app.parent, json.loads(receipt.read_text())))
    elif mode in ('check', 'prepare', 'apply'):
        identity = signer(app)
        if mode == 'check' and int(platform.mac_ver()[0].split('.')[0]) < 14:
            print('current')
            return
        if mode == 'check' and args:
            # Compare only build inputs. Never execute a fetched script during a check.
            if not re.fullmatch('[0-9a-f]{40}', args[0]):
                raise ValueError('Invalid revision')
            inputs = ('Sources', 'Resources/eye_keymap.json', 'tools/build.sh', 'tools/make_icon.swift')
            diff = subprocess.run(['/usr/bin/git', '-C', str(root), 'diff', '--quiet', 'HEAD', args[0],
                                   '--', *(str(SOURCE / path) for path in inputs)])
            if diff.returncode:
                if diff.returncode != 1:
                    raise ValueError('Cannot compare companion versions')
                current(app.parent / NAME, identity, '')
                print('pending')
                return
        plan = prepare(root, app.parent, identity, mode == 'prepare')
        if mode == 'check':
            print('pending' if plan.get('pending') else 'current')
        elif mode == 'apply':
            print(apply(root, app.parent, plan))
    else:
        raise ValueError('Unknown companion action')


if __name__ == '__main__':
    try:
        main()
    except ForeignTarget:
        print('foreign')
