"""illuminati-agent (tools/illuminati_agent) end to end with a fake model server: the loop reads, edits and checks
through the app's file bridge (workspace_mcp.py) in a temporary folder, delete and paths outside the folder are not
available, and its own scratch folder is gone afterwards. The Hermes tools (the default --style) give Hermes's
names and result shapes over the same bridge. ILLUMINATI_AGENT_BIN names the built command (run_mode2.sh)."""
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
    def run_agent(self, work, scratch, replies, *extra):
        FakeModel.bodies = []
        FakeModel.replies = list(replies)
        server = HTTPServer(('127.0.0.1', 0), FakeModel)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            done = subprocess.run([BIN, '--workdir', str(work), '--prompt', 'Fix add so the test passes.',
                                   '--check', json.dumps([sys.executable, '-m', 'unittest', '-q', 'test_calc']),
                                   '--base-url', 'http://127.0.0.1:%d/v1' % server.server_address[1], '--model', 'fake', *extra],
                                  capture_output=True, text=True, timeout=120, env=dict(os.environ, TMPDIR=str(scratch)))
        finally:
            server.shutdown(); server.server_close()
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return [json.loads(line) for line in done.stdout.splitlines() if line.strip()]

    def folder(self):
        root = pathlib.Path(tempfile.mkdtemp())
        work, scratch, outside = root / 'work', root / 'tmp', root / 'outside.txt'
        work.mkdir(); scratch.mkdir(); outside.write_text('keep')
        (work / 'calc.py').write_text('def add(a, b):\n    return a - b\n')
        (work / 'test_calc.py').write_text('import unittest\nfrom calc import add\n\nclass T(unittest.TestCase):\n    def test_add(self):\n        self.assertEqual(add(2, 3), 5)\n')
        return work, scratch, outside

    def test_hermes_tools_over_the_file_bridge(self):
        work, scratch, outside = self.folder()
        events = self.run_agent(work, scratch, [
            call('read_file', {'path': 'calc.py'}, 'r1'),
            call('read_file', {'path': 'test_calc.py', 'offset': '-2'}, 'r2'),
            call('read_file', {'path': '.'}, 'r3'),
            call('read_file', {'path': 'lib/calc.py'}, 'r4'),
            call('search_files', {'pattern': 'return'}, 's1'),
            call('search_files', {'pattern': 'Calc\\.py', 'target': 'files'}, 's2'),
            call('search_files', {'pattern': 'add', 'output_mode': 'count', 'file_glob': '**/*.py'}, 's3'),
            call('patch', {'path': 'calc.py', 'old_string': 'return a * b', 'new_string': 'return a + b'}, 'p1'),
            call('patch', {'path': 'calc.py', 'old_string': 'return a - b', 'new_string': 'return a + b'}, 'p2'),
            call('write_file', {'path': 'notes/new.txt', 'content': 'hi\n'}, 'w1'),
            call('write_file', {'path': str(outside), 'content': 'changed'}, 'w2'),
            call('run_check', {}, 'c1'),
            call('edit_file', {'path': 'calc.py', 'old_string': 'a', 'new_string': 'b'}, 'e1'),
            {'role': 'assistant', 'content': 'Fixed add().'}])
        self.assertEqual(events[-1]['type'], 'final', events[-1])
        results = [e for e in events if e['type'] == 'tool_result']
        self.assertEqual(len(results), 13)
        text = [e['text'] for e in results]
        out = [json.loads(t) if t.startswith('{') else None for t in text]
        self.assertEqual(text[0], '1|def add(a, b):\n2|    return a - b', 'a read is plain numbered lines, not JSON (code keeps its backslashes)')
        self.assertEqual(text[1], '5|    def test_add(self):\n6|        self.assertEqual(add(2, 3), 5)', 'a negative offset reads the last lines')
        self.assertTrue(out[2]['is_directory'] and {'path': 'calc.py', 'size': 32} in out[2]['entries'], out[2])
        self.assertTrue(results[3]['failed'] and out[3]['similar_files'] == ['calc.py'], out[3])
        self.assertEqual(text[4], 'calc.py:2:return a - b')
        self.assertEqual(text[5], 'calc.py\ntest_calc.py')
        self.assertEqual(text[6], 'calc.py:1\ntest_calc.py:3')
        self.assertTrue(results[7]['failed'] and out[7]['error'].startswith('Could not find a match for old_string in calc.py'), out[7])
        self.assertFalse(results[8]['failed'])
        self.assertTrue(text[8].startswith('Patched calc.py:\n--- a/calc.py') and '-    return a - b\n+    return a + b' in text[8], text[8])
        self.assertEqual(out[9], {'success': True, 'path': 'notes/new.txt', 'bytes_written': 3})
        self.assertTrue(results[10]['failed'] and 'error' in out[10], out[10])
        self.assertTrue(results[12]['failed'] and 'Unknown tool' in out[12]['error'], 'the bridge names are not offered beside the Hermes ones')
        self.assertTrue(results[11]['text'].startswith('exit code: 0'), results[11])
        self.assertEqual((work / 'calc.py').read_text(), 'def add(a, b):\n    return a + b\n')
        self.assertEqual((work / 'notes' / 'new.txt').read_text(), 'hi\n')
        self.assertEqual(outside.read_text(), 'keep')
        self.assertEqual({tool['function']['name'] for tool in FakeModel.bodies[0]['tools']}, {'read_file', 'search_files', 'patch', 'write_file', 'run_check'})
        system = FakeModel.bodies[0]['messages'][0]['content']
        self.assertIn('# Tool-use enforcement', system); self.assertIn('run_check', system); self.assertTrue(str(work) in system or str(work.resolve()) in system, 'the brief names the folder')
        self.assertEqual([p.name for p in scratch.iterdir()], [])

    def test_loop_through_the_file_bridge(self):
        work, scratch, outside = self.folder()
        events = self.run_agent(work, scratch, [call('read_document', {'path': 'calc.py'}, 'r1'),
                             call('edit_file', {'path': 'calc.py', 'old_string': 'return a - b', 'new_string': 'return a + b'}, 'e1'),
                             call('run_check', {}, 'c1'),
                             call('delete_file', {'path': 'test_calc.py'}, 'd1'),
                             call('write_file', {'path': str(outside), 'content': 'changed'}, 'w1'),
                             {'role': 'assistant', 'content': 'Fixed add().'}], '--style', 'basic')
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
