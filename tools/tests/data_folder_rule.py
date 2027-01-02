# The data folder rule and the app's wiring, checked from the source (run_mode2 stage 1 and update_check.sh):
# only the app picks the real data folder, before it makes anything that reads it.
import os
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
from pathlib import Path
s = Path('app/macos/main.swift').read_text()
call, start = s.find('AccountStore.useRealHome()'), s.find('AppDelegate()')
assert 0 <= call < start, 'main.swift must call AccountStore.useRealHome() before AppDelegate()'
assert s.count('useRealHome()') == 1, 'only main.swift chooses the real data folder'
import subprocess
users = subprocess.run(['grep', '-rl', '--include=*.swift', 'useRealHome()', 'app', 'tools'], capture_output=True, text=True).stdout.split()
assert sorted(users) == ['app/macos/main.swift', 'app/modules/AIAccounts/Accounts.swift', 'tools/tests/real_home.swift'], users
# The runtime's one public test hook (a fake CLI for runtime_contract.swift) is never set by the app.
hooked = subprocess.run(['grep', '-rl', '--include=*.swift', 'toolForTests', 'app/macos'], capture_output=True, text=True).stdout.split()
assert hooked == [], hooked
# C0: every `extension Discussion` is classified in docs/modules-history.md ("Chat, step C0"): a = Chat takes it whole, b = a shell
# whose logic is another module's public function. A new block fails here until it gets its row (and the table).
import glob, re
expected = {'AgentRooms': 'a', 'Attachments': 'aaa', 'ChatFind': 'a', 'ChatSearch': 'a', 'ChatTools': 'a',
            'DeviceSync': 'a', 'Enterprise': 'ab', 'Peer': 'b', 'ProjectChat': 'b', 'ProjectCreate': 'b',
            'RoomDocuments': 'a', 'Route': 'a', 'SidebarProjects': 'a', 'SpaceView': 'b', 'SubRoomViews': 'a', 'TodoChatsApp': 'a'}
def blocks(text):
    lines, out, i = text.split('\n'), [], 0
    while i < len(lines):
        if lines[i].startswith('extension Discussion'):
            j = i
            while lines[j] != '}': j += 1
            out.append('\n'.join(lines[i:j + 1])); i = j
        i += 1
    return out
# C1: the blocks live in AIChat now (with Discussion's state); the app adds none (it sees only public names).
assert not [f for f in glob.glob('app/macos/*.swift') if blocks(Path(f).read_text())], 'the app has no extension Discussion (C1)'
def swift_files(folder):
    base = Path(folder)
    return sorted(p for p in base.rglob('*.swift') if p.is_file() and not any(part.startswith('.') for part in p.relative_to(base).parts))
found = {}
for f in swift_files('app/modules/AIChat'):
    b = blocks(f.read_text())
    if b:
        key = f.stem if f.parent == Path('app/modules/AIChat') else f.relative_to('app/modules/AIChat').with_suffix('').as_posix()
        found[key] = b
assert {k: len(v) for k, v in found.items()} == {k: len(v) for k, v in expected.items()}, ({k: len(v) for k, v in found.items()}, 'classify new extension Discussion blocks in docs/MODULES.md')
# Meeting's two (b, a) are gone (E5b: MeetingRun, HeldMeetingRun and Discussion.swift's own body), Debate's and Vote's
# (a, a) too (E5c1: DebateRun, VoteRun), Collaboration's (a) (E5c2: CollaborationRun), Solo's second (a) (E5e1: into SpaceView's),
# Delegate's (b) (E5d: SplitScheduler, Split's texts), Solo's first (a) (8-6: SoloPrompt, the chat's part in promptInput)
# and ChatGoal's (a) (8-8: GoalScheduler; the lock wait is RunScheduler.acquireWaiting).
assert sum(len(v) for v in found.values()) == 19, 'the C0 table has 28 rows, Meeting\'s, Debate\'s, Vote\'s, Collaboration\'s, both of Solo\'s, Delegate\'s and ChatGoal\'s nine gone'
# The chat side calls none of these by name: the app connects them (ChatLinksApp.swift) or the module reads them.
direct = re.compile(r'PlanLink|DeviceSync\b(?!\.swift)|NativeSessions\.purgeRoom|WorkspaceBackup\.purgeRoom|RoomDocuments\.directory')
chat = Path('app/modules/AIChat/Discussion.swift').read_text()
hits = [m.group() for m in direct.finditer(chat)] + [(k, m.group()) for k, v in found.items() for b in v for m in direct.finditer(b)]
assert hits == [], hits
call, start = s.find('ChatLinksApp.connect()'), s.find('AppDelegate()')
assert 0 <= s.find('useRealHome()') < call < start and s.count('ChatLinksApp.connect()') == 1, 'main.swift connects the chat store once, before AppDelegate()'
screens = s.find('ChatScreensApp.connect()')
assert call < screens < start and s.count('ChatScreensApp.connect()') == 1, 'main.swift connects the chat window to the app screens once, before AppDelegate()'
# I: Integrations (outside MCP, Mac control) holds no tool provider: ToolHub's providers are the app's or a feature
# module's. Only the app imports it; it depends on lower modules only.
import os
integ = swift_files('app/modules/AIIntegrations')
assert integ and not [f for f in integ if re.search(r'\bToolProvider\b|\bToolHub\b|\bToolContext\b', f.read_text())], 'no tool provider in AIIntegrations'
assert Path('app/modules/AIIntegrations/dependencies').read_text().split() == ['AIAccounts', 'AILocalization', 'AIRuntime', 'AIWorkspace', 'AIModels']  # AIModels: AIRuntime's interface
assert [str(f) for f in swift_files('app/modules') if re.search(r'^import AIIntegrations', f.read_text(), re.M)] == [], 'feature modules do not import AIIntegrations'
assert 'extension ExternalMCP: @retroactive ToolProvider' in Path('app/macos/ExternalMCPTools.swift').read_text(), 'the app makes the outside servers a provider'
# AI Face is one of the outside servers (the user adds it), started after the bridge's socket; no link or socket of its own.
assert s.find('ToolHub.shared.start()') < s.find('ExternalMCP.shared.start()') and 'FaceLink' not in s and not Path('app/modules/AIIntegrations/FaceLink.swift').exists()
# The tool providers in their order (first(where:) picks by it): the app lists them, ten are AIChat's.
hub = Path('app/macos/ToolHub.swift').read_text()
order = re.search(r'static var appProviders: \[ToolProvider\] \{ \[(.*?)\] \}', hub).group(1).replace(' ', '').split(',')
assert order == ['GitLink.shared', 'PlanLink.shared', 'GoalLink.shared', 'PeerLink.shared', 'ConveneLink.shared', 'DelegateLink.shared', 'ChatLink.shared',
                 'ChatNoteTools.shared', 'MemoryLink.shared', 'ProjectMakerLink.shared', 'TaskLink.shared', 'TodoAddLink.shared', 'CoordinatorLink.shared', 'OpenRoomTools.shared', 'StorageLink.shared', 'PictureLink.shared', 'ExternalMCP.shared', 'MendeleyTools.shared', 'SkillLink.shared', 'AskLink.shared', 'JobLink.shared', 'AssistantTools.shared', 'AssistantFiles.shared'], order
# Settings stay in UserDefaults.app (the throwaway home's suite outside the app): no .standard writes in tools, no @AppStorage
# without store:, and a test suite is a path in a temp folder, since a plain name leaves a plist in ~/Library/Preferences.
grep = lambda pattern, *where: subprocess.run(['grep', '-rnE', '--include=*.swift', pattern, *where], capture_output=True, text=True).stdout.splitlines()
assert grep(r'UserDefaults\.standard\.(set|remove)\(', 'tools') == [], grep(r'UserDefaults\.standard\.(set|remove)\(', 'tools')
assert [l for l in grep(r'@AppStorage\(', 'app') if 'store:' not in l] == [], 'give @AppStorage store: .app'
suites = [l for l in grep(r'UserDefaults\(suiteName:', 'app', 'tools') if not re.search(r'suiteName: (NSTemporaryDirectory\(\)|\w+(\.path)? \+ "/)', l)]
assert suites == [], ('a UserDefaults suite must be a path in a temp folder', suites)
# App files see a module's public names only; @testable is for tests.
assert subprocess.run(['grep', '-rl', '@testable', 'app'], capture_output=True, text=True).stdout.split() == [], 'no @testable import in app files'
