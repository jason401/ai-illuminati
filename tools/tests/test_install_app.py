"""Installer transactions with disposable bundles and simulated macOS process APIs."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('installer', Path(__file__).resolve().parents[1] / 'install_app.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
real_stop_app = m.stop_app
spec = importlib.util.spec_from_file_location('companion', Path(__file__).resolve().parents[1] / 'companion.py')
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.support = self.root / 'support'
        self.staged = self.root / 'staged.app'
        self.target = self.root / 'Applications/App.app'
        self.current = self.root / 'old.app'
        for app, content in [(self.staged, 'new'), (self.current, 'old'), (self.target, 'old')]:
            app.mkdir(parents=True)
            (app / 'content').write_text(content)
        for name, replacement in [('requirement', lambda _: 'pinned'), ('verify', lambda *_, **kwargs: None),
                                  ('info', lambda _: {'AISourceRevision': 'revision'}),
                                  ('alive', lambda _: False), ('stop_app', lambda _: None), ('app_pids', lambda _: [])]:
            mock = patch.object(m, name, replacement)
            mock.start()
            self.addCleanup(mock.stop)

    def run_install(self):
        m.install(self.staged, self.target, self.current, self.support, 999, 'token', True)

    def started(self, *args, **kwargs):
        m.atomic_json(self.support / 'updates/token.ack', {'revision': 'revision', 'pid': 888})

    def test_success_acknowledged_before_success(self):
        with patch.object(m.subprocess, 'run', self.started):
            self.run_install()
        self.assertEqual((self.target / 'content').read_text(), 'new')
        self.assertEqual(json.loads((self.support / 'update.json').read_text())['status'], 'updated')
        self.assertFalse((self.support / 'updates/transaction.json').exists())
        self.assertEqual(json.loads((self.support / 'update.json').read_text())['previous'], 'revision')

    def test_update_replaces_bundled_coordinator_skill(self):
        path = Path('Contents/Resources/skills/coordinator/SKILL.md')
        for app, version in [(self.target, 'old'), (self.staged, 'new')]:
            (app / path).parent.mkdir(parents=True)
            (app / path).write_text(version)
        with patch.object(m.subprocess, 'run', self.started):
            self.run_install()
        self.assertEqual((self.target / path).read_text(), 'new')

    def test_running_companion_keeps_requested_revision(self):
        with patch.object(m.subprocess, 'run', self.started), patch.object(m, 'install_companion', return_value='running'):
            self.run_install()
        state = json.loads((self.support / 'update.json').read_text())
        self.assertEqual((state['lastCompanion'], state['lastCompanionRevision']), ('running', 'revision'))
        self.assertEqual(state['status'], 'updated')

    def test_companion_failure_after_ack_keeps_main(self):
        def fail(staged, target):
            self.assertEqual((target / 'content').read_text(), 'new')
            self.assertFalse((self.support / 'updates/transaction.json').exists())
            raise RuntimeError('companion failed')
        with patch.object(m.subprocess, 'run', self.started), patch.object(m, 'install_companion', fail):
            self.run_install()
        state = json.loads((self.support / 'update.json').read_text())
        self.assertEqual((state['status'], state['lastCompanion']), ('updated', 'failed'))
        self.assertEqual((self.target / 'content').read_text(), 'new')

    def test_launch_failure_restores_previous(self):
        with patch.object(m.subprocess, 'run', side_effect=RuntimeError('launch failed')):
            with self.assertRaises(RuntimeError):
                self.run_install()
        self.assertEqual((self.target / 'content').read_text(), 'old')
        self.assertEqual(json.loads((self.support / 'update.json').read_text())['status'], 'failed')

    def test_wrong_ack_restores_previous(self):
        def wrong(*args, **kwargs):
            m.atomic_json(self.support / 'updates/token.ack', {'revision': 'wrong'})
        with patch.object(m.subprocess, 'run', wrong), patch.object(m, 'install_companion') as apply:
            with self.assertRaises(ValueError):
                self.run_install()
            apply.assert_not_called()
        self.assertEqual((self.target / 'content').read_text(), 'old')

    def test_signature_failure_does_not_touch_target(self):
        with patch.object(m, 'verify', side_effect=ValueError('wrong identity')):
            with self.assertRaises(ValueError):
                self.run_install()
        self.assertEqual((self.target / 'content').read_text(), 'old')

    def test_first_install_failure_preserves_original(self):
        m.shutil.rmtree(self.target)
        with patch.object(m.subprocess, 'run', side_effect=RuntimeError('launch failed')):
            with self.assertRaises(RuntimeError):
                self.run_install()
        self.assertFalse(self.target.exists())
        self.assertEqual((self.current / 'content').read_text(), 'old')

    def test_cancel_preparation_does_not_touch_running_app(self):
        with patch.object(m, 'alive', return_value=True), patch.object(m.time, 'sleep', side_effect=InterruptedError('cancel')):
            with self.assertRaises(InterruptedError):
                self.run_install()
        self.assertEqual((self.target / 'content').read_text(), 'old')
        self.assertEqual(json.loads((self.support / 'updates/transaction.json').read_text())['phase'], 'failed')

    def test_interrupted_transaction_requires_recovery(self):
        updates = self.support / 'updates'
        updates.mkdir(parents=True)
        m.atomic_json(updates / 'transaction.json', {'phase': 'swapping'})
        with self.assertRaisesRegex(RuntimeError, 'recover'):
            self.run_install()
        self.assertEqual((self.target / 'content').read_text(), 'old')

    def test_recover_swap_from_backup(self):
        updates = self.support / 'updates'
        updates.mkdir(parents=True)
        work = self.target.parent / '.ai-illuminati-install-test'
        work.mkdir()
        self.target.rename(work / 'previous.app')
        m.atomic_json(updates / 'transaction.json', dict(phase='swapping', target=str(self.target),
                      current=str(self.current), work=str(work)))
        with patch.object(m.subprocess, 'run'):
            m.recover(self.support)
        self.assertEqual((self.target / 'content').read_text(), 'old')

    def test_hung_candidate_preserves_backup(self):
        with patch.object(m.subprocess, 'run', side_effect=RuntimeError('launch failed')):
            with patch.object(m, 'stop_app', side_effect=RuntimeError('still running')):
                with self.assertRaises(RuntimeError):
                    self.run_install()
        record = json.loads((self.support / 'updates/transaction.json').read_text())
        self.assertTrue((Path(record['work']) / 'previous.app').exists())

    def test_remote_install_waits_longer_and_records_it(self):
        records = []
        def started(*args, **kwargs):
            records.append(json.loads((self.support / 'updates/transaction.json').read_text()))
            self.started()
        with patch.object(m.subprocess, 'run', started):
            m.install(self.staged, self.target, self.current, self.support, 999, 'token', False, remote=True)
        self.assertTrue(records[0]['remote'])
        self.assertEqual(records[0]['ackSeconds'], m.REMOTE_ACK_SECONDS)
        self.assertGreater(m.REMOTE_ACK_SECONDS, m.ACK_SECONDS)
        state = json.loads((self.support / 'update.json').read_text())
        self.assertEqual((state['lastResult'], state['lastRemote']), ('installed', '1'))
        self.assertTrue(all(isinstance(value, str) for value in state.values()))

    def test_remote_install_without_ack_rolls_back(self):
        # The new app never writes the ack (its phone page did not come up): the old app comes back.
        opened = []
        (self.support / 'updates').mkdir(parents=True)
        (self.support / 'updates/install.log').write_text('starting\nlast line here\n')
        with patch.object(m, 'REMOTE_ACK_SECONDS', 0.3), patch.object(m.subprocess, 'run', lambda args, **kw: opened.append(args)):
            with self.assertRaisesRegex(TimeoutError, 'phone page'):
                m.install(self.staged, self.target, self.current, self.support, 999, 'token', False, remote=True)
        self.assertEqual((self.target / 'content').read_text(), 'old')
        self.assertEqual(opened[-1], ['/usr/bin/open', '-n', str(self.current)])
        state = json.loads((self.support / 'update.json').read_text())
        self.assertEqual((state['status'], state['lastResult'], state['lastRemote']), ('failed', 'rolled-back', '1'))
        self.assertEqual(state['lastLog'], 'last line here')
        self.assertTrue(all(isinstance(value, str) for value in state.values()))
        self.assertEqual(json.loads((self.support / 'updates/transaction.json').read_text())['phase'], 'failed')

    def test_first_install_failure_is_not_a_rollback(self):
        m.shutil.rmtree(self.target)
        with patch.object(m.subprocess, 'run', side_effect=RuntimeError('launch failed')):
            with self.assertRaises(RuntimeError):
                self.run_install()
        self.assertEqual(json.loads((self.support / 'update.json').read_text())['lastResult'], 'failed')
    def test_hung_candidate_ignoring_sigterm_is_killed_then_restored(self):
        # The new app hangs and ignores SIGTERM: SIGKILL ends it, the old app is put back and opened again.
        sent, alive = [], {'pids': [4242]}
        def kill(pid, sig):
            sent.append(sig)
            if sig == m.signal.SIGKILL:
                alive['pids'] = []
        opened = []
        with patch.object(m, 'stop_app', real_stop_app), patch.object(m, 'app_pids', lambda _: list(alive['pids'])), \
                patch.object(m.os, 'kill', kill), patch.object(m, 'ACK_SECONDS', 0.2), \
                patch.object(m.time, 'sleep', lambda _: None), \
                patch.object(m.subprocess, 'run', lambda args, **kw: opened.append(args)):
            clock = iter(range(0, 10**6, 1))
            with patch.object(m.time, 'monotonic', lambda: next(clock) * 0.5):
                with self.assertRaises(TimeoutError):
                    self.run_install()
        self.assertEqual(sent, [m.signal.SIGTERM, m.signal.SIGKILL])
        self.assertEqual((self.target / 'content').read_text(), 'old')
        self.assertEqual(opened[-1], ['/usr/bin/open', '-n', str(self.current)])
        self.assertEqual(json.loads((self.support / 'update.json').read_text())['lastResult'], 'rolled-back')

    def test_success_clears_last_log(self):
        with patch.object(m.subprocess, 'run', self.started):
            self.run_install()
        self.assertEqual(json.loads((self.support / 'update.json').read_text())['lastLog'], '')


class CompanionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.source = self.root / c.SOURCE
        self.folder = self.root / 'user/Applications'
        self.folder.mkdir(parents=True)
        self.target = self.folder / c.NAME
        self.candidate = self.source / 'build' / c.NAME
        for path in ('tools/build.sh', 'tools/make_icon.swift', 'Resources/eye_keymap.json', 'Sources/main.swift'):
            file = self.source / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text('fixture')
        self.plan = dict(identity='test', digest=c.fingerprint(self.source))
        self.candidate.mkdir(parents=True)
        (self.candidate / 'digest').write_text(self.plan['digest'])
        for name, replacement in [('verified_digest', lambda app, _: (app / 'digest').read_text()),
                                  ('running', lambda app: False)]:
            mock = patch.object(c, name, replacement)
            mock.start()
            self.addCleanup(mock.stop)
        version = patch.object(c.platform, 'mac_ver', return_value=('14.0', '', ''))
        version.start()
        self.addCleanup(version.stop)

    def apply(self):
        return c.apply(self.root, self.folder, self.plan)

    def test_signer_accepts_codesign_canonical_form_only_for_main(self):
        identity = 'ab' * 20
        with patch.object(c.subprocess, 'run') as run:
            run.return_value.stdout = ''
            for anchor in ('anchor', 'certificate root ='):
                run.return_value.stderr = f'designated => identifier "local.aiilluminati" and {anchor} H"{identity}"'
                self.assertEqual(c.signer('app'), identity)
            run.return_value.stderr += ' or true'
            with self.assertRaises(ValueError):
                c.signer('app')

    def test_install_update_and_unchanged(self):
        with patch.object(c.subprocess, 'run') as build:
            self.assertTrue(c.prepare(self.root, self.folder, 'test', False)['pending'])
            build.assert_not_called()
            self.assertEqual(c.prepare(self.root, self.folder, 'test', True), self.plan)
            self.assertEqual(build.call_args.args[0][-1], '--stage')
            self.assertFalse(self.target.exists())
            self.assertEqual(self.apply(), 'installed')
            (self.source / 'README.md').write_text('docs only')
            self.assertEqual(c.prepare(self.root, self.folder, 'test', True), self.plan)
            self.assertEqual(self.apply(), 'current')
            build.assert_called_once()
        (self.source / 'Sources/main.swift').write_text('changed')
        self.plan['digest'] = c.fingerprint(self.source)
        with self.assertRaisesRegex(ValueError, 'Stale'):
            self.apply()
        self.assertNotEqual((self.target / 'digest').read_text(), self.plan['digest'])
        (self.candidate / 'digest').write_text(self.plan['digest'])
        with patch.object(c, 'running', return_value=True):
            self.assertEqual(self.apply(), 'running')
        self.assertNotEqual((self.target / 'digest').read_text(), self.plan['digest'])
        self.assertEqual(self.apply(), 'installed')
        self.assertEqual((self.target / 'digest').read_text(), self.plan['digest'])

    def test_absent_unsupported_or_failed(self):
        with patch.object(c.platform, 'mac_ver', return_value=('13.6', '', '')):
            self.assertEqual(c.prepare(self.root, self.folder, 'test', True), {})
        self.assertEqual(c.prepare(self.folder, self.folder, 'test', True), {})
        self.assertEqual(c.apply(self.root, self.folder, {}), 'absent')
        self.assertEqual(c.apply(self.root, self.folder, {'failed': True}), 'failed')
        self.assertFalse(self.target.exists())

    def test_untrusted_existing_app_is_not_an_update_offer(self):
        self.target.mkdir()
        with patch.object(c, 'verified_digest', side_effect=ValueError('wrong signer')), \
                patch.object(c.subprocess, 'run') as build:
            with self.assertRaises(c.ForeignTarget):
                c.prepare(self.root, self.folder, 'test', True)
            build.assert_not_called()
        self.assertEqual(c.apply(self.root, self.folder, {'foreign': True}), 'foreign')
        self.assertTrue(self.target.exists())

    def test_failed_build_does_not_publish_stale_candidate(self):
        app = self.root / 'Main.app'
        resources = app / 'Contents/Resources'
        resources.mkdir(parents=True)
        with patch.object(c.sys, 'argv', ['companion', 'stage', str(self.root), str(app)]), \
                patch.dict(c.os.environ, AI_SIGNER='test', AI_INSTALL_DIR=str(self.folder)), \
                patch.object(c.subprocess, 'run', side_effect=RuntimeError('build error')):
            c.main()
        plan = json.loads((resources / 'companion.json').read_text())
        self.assertEqual(c.apply(self.root, self.folder, plan), 'failed')
        self.assertFalse(self.target.exists())

    def test_refuse_links_and_wrong_signature(self):
        self.target.symlink_to(self.candidate)
        with self.assertRaises(ValueError):
            self.apply()
        self.target.unlink()
        with patch.object(c, 'verified_digest', side_effect=ValueError('wrong signer')):
            with self.assertRaises(ValueError):
                self.apply()
        self.assertFalse(self.target.exists())


if __name__ == '__main__':
    unittest.main()
