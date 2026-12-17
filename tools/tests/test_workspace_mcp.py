import importlib.util, io, json, pathlib, tempfile, unittest, os, zipfile
from unittest.mock import patch
spec=importlib.util.spec_from_file_location('workspace_mcp',pathlib.Path(__file__).parents[2]/'app/resources/workspace_mcp.py')
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.root=pathlib.Path(self.tmp.name);self.folder=self.root/'sources';self.folder.mkdir()
        self.cache=self.root/'cache'
        self.ws=module.Workspace({'roots':[{'path':str(self.folder),'directory':True}],'level':'view','cache':str(self.cache),'extractor':'unused'})
    def tearDown(self): self.tmp.cleanup()
    def test_bridge_ordinary_timeout_override(self):
        self.ws.hub = 'fixture.sock'
        # No elapsed-time assumption: inspect the exact socket limit the real bridge selects.
        for value, expected in [(None, 15), ('1', 1), ('bad', 15), ('0', 15), ('-1', 15), ('nan', 15), ('inf', 15)]:
            with self.subTest(value=value), patch.dict(os.environ, {}, clear=True), patch.object(module.socket, 'socket') as factory:
                if value is not None: os.environ['AI_ILLUMINATI_TEST_BRIDGE_TIMEOUT'] = value
                sock = factory.return_value.__enter__.return_value
                sock.recv.return_value = b'{}\n'
                self.ws.ask_hub({'name': 'set_expression'})
                sock.settimeout.assert_called_once_with(expected)
                sock.settimeout.reset_mock()
                self.ws.ask_hub({'op': 'tools'})
                sock.settimeout.assert_called_once_with(15)
                sock.settimeout.reset_mock()
                self.ws.ask_hub({'name': 'git_status'})
                sock.settimeout.assert_called_once_with(3610)
                # Sub-room tools wait for an approval card, work trees or reports (delegate_result up to 300 s); a Mendeley
                # save, folder, document or annotation change waits for its card (and a save uploads the PDF); a reference check
                # may fetch a free PDF. ask_user, run_outside_sandbox and job_start wait for the user's card too (job_start
                # timed out after 15 s and the job could still start on a late allow); job_stop waits up to 9 s for the group. mac_run
                # runs up to 20 Mac steps, each of which may wait for a card.
                for name in ('ask_user', 'run_outside_sandbox', 'job_start', 'job_status', 'job_stop', 'delegate_plan', 'delegate_result', 'sub_report', 'mendeley_save_pdf', 'mendeley_reference_check', 'mendeley_reference_add', 'mendeley_folder_add', 'mendeley_folder_delete',
                             'mendeley_document_update', 'mendeley_document_trash', 'mendeley_document_delete', 'mendeley_trash_restore', 'mendeley_file_delete',
                             'mendeley_note_add', 'mendeley_highlight_add', 'mendeley_annotation_update', 'mendeley_annotation_delete', 'mac_run'):
                    sock.settimeout.reset_mock()
                    self.ws.ask_hub({'name': name})
                    sock.settimeout.assert_called_once_with(3610)
    def test_inventory_is_lazy_even_for_1500_pages(self):
        for i in range(15): (self.folder/('%02d.pdf'%i)).write_bytes(b'not opened during link')
        self.assertEqual(len(self.ws.list_files()),15);self.assertFalse(self.cache.exists())
    def test_outside_and_symlink_blocked(self):
        target=self.root/'outside.txt';target.write_text('private')
        (self.folder/'escape').symlink_to(target)
        for value in ('../outside.txt','escape',str(target)):
            with self.assertRaises(PermissionError):self.ws.read_document(value)
    def test_on_demand_cache_and_invalidation(self):
        path=self.folder/'notes.txt';path.write_text('value 247')
        first=json.loads(self.ws.read_document('notes.txt')[0]['text'])
        second=json.loads(self.ws.read_document('notes.txt')[0]['text'])
        self.assertFalse(first['cache_hit']);self.assertTrue(second['cache_hit'])
        path.write_text('value 386 changed')
        third=json.loads(self.ws.read_document('notes.txt')[0]['text'])
        self.assertFalse(third['cache_hit']);self.assertIn('386',third['text'])
    def test_code_file_line_range(self):
        (self.folder/'code.swift').write_text(''.join('line %d\n'%i for i in range(1,1520)))
        whole=json.loads(self.ws.read_document('code.swift')[0]['text'])
        self.assertIn('line 1519',whole['text'])
        part=json.loads(self.ws.read_document('code.swift',start=1100,end=1800)[0]['text'])
        self.assertTrue(part['text'].startswith('[lines 1100-1519 of 1519]\nline 1100\n'));self.assertNotIn('line 1099\n',part['text'])
        self.assertEqual(part['total_lines'],1519);self.assertIsNone(part['next_offset'])
        rest=json.loads(self.ws.read_document('code.swift',start=1500)[0]['text'])
        self.assertIn('line 1519',rest['text']);self.assertNotIn('line 1499\n',rest['text'])
    def test_missing_path_suggests_same_name_files(self):
        (self.folder/'app'/'macos').mkdir(parents=True);(self.folder/'app'/'macos'/'Discussion.swift').write_text('x')
        try: self.ws.read_document('Discussion.swift')
        except Exception as e: entry=json.loads(self.ws.read_failure({'path':'Discussion.swift'},e)[0]['text'])['read_failed']
        self.assertEqual(entry['similar'],[str((self.folder/'app'/'macos'/'Discussion.swift').resolve())]);self.assertIn('Same-name',entry['hint'])
        entry=json.loads(self.ws.read_failure({'path':'/etc/passwd'},PermissionError('outside'))[0]['text'])['read_failed']
        self.assertNotIn('similar',entry)
    def test_search_files_greps_inside_roots_only(self):
        (self.folder/'app').mkdir();(self.folder/'app'/'a.swift').write_text('let x = 1\nfunc runTurn() {}\n')
        (self.folder/'b.txt').write_text('RUNTURN here');(self.folder/'blob.bin').write_bytes(b'\0runTurn')
        (self.folder/'.hidden').write_text('runTurn');target=self.root/'outside.txt';target.write_text('runTurn')
        (self.folder/'escape.txt').symlink_to(target)
        found=json.loads(self.ws.call('search_files',{'query':r'runTurn\('})[0]['text'])
        self.assertEqual(found['matches'],[{'path':str((self.folder/'app'/'a.swift').resolve()),'line':2,'text':'func runTurn() {}'}])
        loose=self.ws.search_files('runturn',ignore_case=True,pattern='*.txt')
        self.assertEqual([pathlib.Path(m['path']).name for m in loose['matches']],['b.txt'])
        self.assertTrue(self.ws.search_files('.',max_results=1)['truncated'])
        with self.assertRaises(PermissionError):self.ws.search_files('x',path=str(target))
        with self.assertRaises(ValueError):self.ws.search_files('(')
    def test_view_exposes_no_mutations(self):
        self.assertEqual([t['name'] for t in self.ws.tools()],['list_files','search_files','read_document'])
        with self.assertRaises(PermissionError):self.ws.call('write_file',{'path':'notes.txt','content':'bad'})
    def test_screen_only_bridge_relays_image_and_refuses_file_calls(self):
        screenshot = {'content': [{'type': 'image', 'mimeType': 'image/png', 'data': 'aW1hZ2U='},
                                  {'type': 'text', 'text': 'scale'}]}
        tool = {'name': 'mac_screenshot'}
        calls = [{'id': 1, 'method': 'tools/list'},
                 {'id': 2, 'method': 'tools/call', 'params': {'name': 'mac_screenshot'}},
                 {'id': 3, 'method': 'tools/call', 'params': {'name': 'list_files'}}]
        with patch.object(module.Workspace, 'ask_hub', side_effect=[{'tools': [tool]}, screenshot]) as hub:
            ws = module.Workspace(dict(self.ws.manifest, tools='fixture.sock', appToolsOnly=True))
            with patch.object(module.sys, 'stdin', io.StringIO('\n'.join(map(json.dumps, calls)))), \
                 patch.object(module.sys, 'stdout', io.StringIO()) as output:
                module.serve(ws)
                listed, image, rejected = [json.loads(line)['result'] for line in output.getvalue().splitlines()]
        self.assertEqual(listed, {'tools': [tool]})
        self.assertEqual(image, screenshot)
        self.assertTrue(rejected['isError'])
        self.assertEqual(hub.call_count, 2)
    def test_writes_require_backup_and_restore_boundary(self):
        self.ws.manifest['level']='write'
        with self.assertRaises(PermissionError): self.ws.write_file('edit.txt',content='bad')
        backup=self.root/'backup';backup.mkdir()
        (backup/'complete.json').write_text(json.dumps({'roots':self.ws.manifest['roots'],'restored':False}))
        self.ws.manifest['backup']=str(backup)
        self.ws.write_file('edit.txt',content='modified')
        self.ws.write_file('new.txt',content='created')
        self.assertEqual((self.folder/'edit.txt').read_text(),'modified')
        self.ws.write_file('code.py',content='a = 1\nb = 1\n')
        with self.assertRaises(ValueError):self.ws.edit_file('code.py','= 1','= 2')
        with self.assertRaises(ValueError):self.ws.edit_file('code.py','missing','x')
        self.assertEqual(self.ws.edit_file('code.py','b = 1','b = 2')['replacements'],1)
        self.assertEqual(self.ws.edit_file('code.py','= ','== ',replace_all=True)['replacements'],2)
        self.assertEqual((self.folder/'code.py').read_text(),'a == 1\nb == 2\n')
        self.ws.delete_file('new.txt');self.assertFalse((self.folder/'new.txt').exists())
        with self.assertRaises(PermissionError):self.ws.write_file('../outside',content='bad')
        (backup/'complete.json').write_text(json.dumps({'roots':self.ws.manifest['roots'],'restored':True}))
        with self.assertRaises(PermissionError):self.ws.delete_file('edit.txt')
        with self.assertRaises(PermissionError):self.ws.edit_file('edit.txt','modified','bad')
    def test_chat_folder_writable_without_backup_other_roots_read_only(self):
        own=self.root/'chat';own.mkdir()
        ws=module.Workspace({'roots':[{'path':str(own),'directory':True,'writable':True},{'path':str(self.folder),'directory':True}],'level':'view','cache':str(self.cache),'extractor':'unused'})
        self.assertIn('write_file',[t['name'] for t in ws.tools()])
        ws.write_file('draft.md',content='methods')
        self.assertEqual((own/'draft.md').read_text(),'methods')
        ws.delete_file('draft.md');self.assertFalse((own/'draft.md').exists())
        with self.assertRaises(PermissionError):ws.write_file(str(self.folder/'bad.txt'),content='bad',root=1)
        with self.assertRaises(PermissionError):ws.delete_file(str(own))
    def test_knowledge_paths_deny_workspace_mutations(self):
        store = self.folder / 'support' / 'skills'
        store.mkdir(parents=True)
        skill = store / 'SKILL.md'
        skill.write_text('original')
        ws = module.Workspace(dict(self.ws.manifest,
                                   roots=[dict(self.ws.manifest['roots'][0], writable=True)],
                                   protectedWritePaths=[str(store)]))
        with self.assertRaises(PermissionError): ws.write_file(str(store / 'new.md'), content='bad')
        with self.assertRaises(PermissionError): ws.edit_file(str(skill), 'original', 'bad')
        with self.assertRaises(PermissionError): ws.delete_file(str(store.parent))
        self.assertEqual(skill.read_text(), 'original')
        ws.write_file('support/chats/test.work/files/note.txt', content='chat')
        self.assertEqual((store.parent / 'chats/test.work/files/note.txt').read_text(), 'chat')
    def test_office_images_are_on_demand_and_cached(self):
        p=self.folder/'draft.docx'
        with zipfile.ZipFile(p,'w') as z:
            z.writestr('word/document.xml','<document><p><t>Calibration 247 kPa</t></p></document>')
            z.writestr('word/media/image1.png',b'image data')
        self.ws.read_document('draft.docx')
        converted=json.dumps({'pages':[{'page':1,'text':'','image':'aW1hZ2U=','mime':'image/png'}]}).encode()
        with patch.object(module.subprocess,'check_output',return_value=converted) as extract:
            first=self.ws.read_document('draft.docx',images=True)
            second=self.ws.read_document('draft.docx',images=True)
            self.assertEqual(extract.call_count,1)
            self.assertEqual([b['type'] for b in first],['text','text','image'])
            self.assertTrue(json.loads(second[0]['text'])['cache_hit'])
    def test_pptx_requested_slide_order_and_notes(self):
        p=self.folder/'slides.pptx'
        with zipfile.ZipFile(p,'w') as z:
            z.writestr('ppt/presentation.xml','<p:presentation xmlns:p="urn:p" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><p:sldId r:id="second"/><p:sldId r:id="first"/></p:presentation>')
            z.writestr('ppt/_rels/presentation.xml.rels','<Relationships><Relationship Id="first" Target="slides/slide1.xml"/><Relationship Id="second" Target="slides/slide2.xml"/></Relationships>')
            z.writestr('ppt/slides/slide1.xml','<slide><t>ONE</t></slide>')
            z.writestr('ppt/slides/slide2.xml','<slide><t>TWO</t></slide>')
            z.writestr('ppt/slides/_rels/slide2.xml.rels','<Relationships><Relationship Type="notesSlide" Target="../notesSlides/notes.xml"/></Relationships>')
            z.writestr('ppt/notesSlides/notes.xml','<notes><t>NOTE 789</t></notes>')
        result=json.loads(self.ws.read_document('slides.pptx',start=1,end=1)[0]['text'])
        self.assertIn('TWO',result['text']);self.assertIn('NOTE 789',result['text']);self.assertNotIn('ONE',result['text'])
if __name__=='__main__' :unittest.main()
