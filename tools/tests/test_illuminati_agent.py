"""illuminati-agent (tools/illuminati_agent) end to end with a fake model server: the loop reads, edits and checks
through the app's file bridge (workspace_mcp.py) in a temporary folder, delete and paths outside the folder are not
available, and its own scratch folder is gone afterwards. ILLUMINATI_AGENT_BIN names the built command (run_mode2.sh)."""
import json, os, pathlib, subprocess, sys, tempfile, threading, unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

BIN = os.environ.get('ILLUMINATI_AGENT_BIN', '')


def call(name, arguments, ident):
    return {'role': 'assistant', 'content': '', 'tool_calls': [{'id': ident, 'type': 'function', 'function': {'name': name, 'arguments': json.dumps(arguments)}}]}


class FakeModel(BaseHTTPRequestHandler):
    replies, bodies = [], []

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        FakeModel.bodies.append(body)
        message = FakeModel.replies.pop(0) if FakeModel.replies else {'role': 'assistant', 'content': 'nothing left'}
        data = json.dumps({'choices': [{'index': 0, 'message': message, 'finish_reason': 'stop'}]}).encode()
        self.send_response(200 if self.path == '/v1/chat/completions' else 404)
        self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(data))); self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_): pass


@unittest.skipUnless(BIN, 'ILLUMINATI_AGENT_BIN is not set')
class IlluminatiAgentTest(unittest.TestCase):
    def test_loop_through_the_file_bridge(self):
        root = pathlib.Path(tempfile.mkdtemp())
        work, scratch, outside = root / 'work', root / 'tmp', root / 'outside.txt'
        work.mkdir(); scratch.mkdir(); outside.write_text('keep')
        (work / 'calc.py').write_text('def add(a, b):\n    return a - b\n')
        (work / 'test_calc.py').write_text('import unittest\nfrom calc import add\n\nclass T(unittest.TestCase):\n    def test_add(self):\n        self.assertEqual(add(2, 3), 5)\n')
        FakeModel.bodies = []
        FakeModel.replies = [call('read_document', {'path': 'calc.py'}, 'r1'),
                             call('edit_file', {'path': 'calc.py', 'old_string': 'return a - b', 'new_string': 'return a + b'}, 'e1'),
                             call('run_check', {}, 'c1'),
                             call('delete_file', {'path': 'test_calc.py'}, 'd1'),
                             call('write_file', {'path': str(outside), 'content': 'changed'}, 'w1'),
                             {'role': 'assistant', 'content': 'Fixed add().'}]
        server = HTTPServer(('127.0.0.1', 0), FakeModel)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            done = subprocess.run([BIN, '--workdir', str(work), '--prompt', 'Fix add so the test passes.',
                                   '--check', json.dumps([sys.executable, '-m', 'unittest', '-q', 'test_calc']),
                                   '--base-url', 'http://127.0.0.1:%d/v1' % server.server_address[1], '--model', 'fake'],
                                  capture_output=True, text=True, timeout=120, env=dict(os.environ, TMPDIR=str(scratch)))
        finally:
            server.shutdown(); server.server_close()
        events = [json.loads(line) for line in done.stdout.splitlines() if line.strip()]
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(events[-1], {'type': 'final', 'text': 'Fixed add().', 'seconds': events[-1]['seconds']})
        self.assertEqual([e['name'] for e in events if e['type'] == 'tool_call'], ['read_document', 'edit_file', 'run_check', 'delete_file', 'write_file'])
        results = {e['name']: e for e in events if e['type'] == 'tool_result'}
        self.assertIn('return a - b', results['read_document']['text'])
        self.assertFalse(results['edit_file']['failed'], results['edit_file'])
        self.assertTrue(results['run_check']['text'].startswith('exit code: 0'), results['run_check'])
        self.assertTrue(results['delete_file']['failed'] and 'Unknown tool' in results['delete_file']['text'])
        self.assertTrue(results['write_file']['failed'], results['write_file'])
        self.assertEqual((work / 'calc.py').read_text(), 'def add(a, b):\n    return a + b\n')
        self.assertTrue((work / 'test_calc.py').exists())
        self.assertEqual(outside.read_text(), 'keep')
        offered = {tool['function']['name'] for tool in FakeModel.bodies[0]['tools']}
        self.assertEqual(offered, {'list_files', 'search_files', 'read_document', 'write_file', 'edit_file', 'run_check'})
        self.assertEqual(FakeModel.bodies[0]['model'], 'fake')
        self.assertEqual([p.name for p in scratch.iterdir()], [], 'the bridge scratch folder is removed')

    def test_a_failed_model_call_exits_with_failed(self):
        work = pathlib.Path(tempfile.mkdtemp())
        done = subprocess.run([BIN, '--workdir', str(work), '--prompt', 'x', '--base-url', 'http://127.0.0.1:9', '--model', 'fake'],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
        self.assertEqual(json.loads(done.stdout.splitlines()[-1])['type'], 'failed')


if __name__ == '__main__':
    unittest.main()
