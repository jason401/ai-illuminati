import Foundation
import AIRemote

// The phone page's 권한 screen (#perm): the "Mini" button, its sections, the AI rows, the confirm sheet, pairing, view only.
func testPhonePermPage() {
    let html = String(decoding: RemotePage.html(), as: UTF8.self)
    func check(_ parts: [String], _ reason: String) {
        expect(parts.allSatisfy { html.contains($0) }, "phone permissions: \(reason)")
    }
    check([#"<button class="mid" id="listTitle">"#, #"<small class="mac">"#, "#listTitle .mac:not(:empty)::after",
           "$('listTitle').addEventListener('click', () => go('#perm'))", "h === '#perm'", "e.data.open !== '#perm'",
           #"id="perm""#, "current === 'perm' ? loadPerm()"], "Mac button, startup route, push and polling")
    check(["'autoOff'", "'allOff'", "'risky'", "a.lengths", "a.scopes", "a.waits", "✓ ", "permRecent",
           "perm.eye.modes", "perm.ais", "perm.mac", "S.permMacNote"], "live actions, pickers, recent items, Eye, AI and macOS")
    check(["e.status === 409", "e.data.stale", "await loadPerm()", "permSheet(e.data.question, e.data.detail",
           "S.cancel", "S.permOn", "danger:true", "...body, confirm:true", "e.status === 403", "e.data.pair"],
          "confirm the same version, reread stale changes and lose change access on rejection")
    check(["crypto.getRandomValues(new Uint8Array(32))", "toString(16).padStart(2, '0')", "'/api/perm/pair'",
           "localStorage.setItem('permKey'", "localStorage.getItem('permKey')", "'x-perm-key'", "S.permCode",
           "'/api/perm/unpair'", "localStorage.removeItem('permKey')"], "pairing, key header, digits and unpairing")

    // Compile the complete generated script in macOS JavaScriptCore via JXA. Only run the permission
    // renderers, with a tiny in-memory document and no network, persistent storage or real accounts.
    guard let script = html.components(separatedBy: "<script>").last?.components(separatedBy: "</script>").first,
          let start = script.range(of: "let perm = "), let end = script.range(of: "$('updTool').addEventListener"),
          let strings = script.components(separatedBy: "const S = ").last?.components(separatedBy: ";\n").first,
          let escape = script.components(separatedBy: "\n").first(where: { $0.hasPrefix("function esc(") }),
          start.lowerBound < end.lowerBound else { expect(false, "phone permissions: missing page script"); return }
    let exercise = """
    (function () {
    function parsePage() {
    \(script)
    }
    const S = \(strings), ICON_CHEV = '›', navigator = {}, window = {addEventListener() {}}, macName = 'Mini', sheetOpen = false;
    const elements = {}, $ = id => elements[id] || (elements[id] = {addEventListener() {}});
    \(escape)
    \(script[start.lowerBound..<end.lowerBound])
    function check(ok, message) { if (!ok) throw new Error(message); }
    const row = {title:'Terminal', value:'on', choices:['off','on'], applies:true, enabled:true};
    const ai = {id:'a', name:'Example', summary:'Summary', notes:['<private>'], rows:[
      row, {...row, enabled:false}, {...row, applies:false}, {...row, locked:true}, {...row, choices:['off','ask','on']}]};
    perm = {device:'Mini', live:[], canChange:false, sealBroken:true, ais:[ai], choiceTitles:{off:'Off', ask:'Ask', on:'On'},
      auto:{lengths:[], scopes:[], waits:[], recent:[{title:'Recent item', at:'2026-12-27T00:00:00Z', detail:'<test>'}]},
      eye:{mode:'full', modes:['off','risky','full','askAlways'].map(value => ({value, title:value}))},
      mac:[{title:'Screen', ok:true}, {title:'Mic', ok:null}]};
    const draw = () => { renderPerm(); return $('perm').innerHTML; };
    let h = draw();
    check($('chatTitle').textContent === 'Mini · ' + S.perm && h.includes(S.permPair) && h.includes(S.permSeal), 'view only');
    check(!h.includes('class="group live"') && !h.includes('Recent item') && h.includes('class="status ok"'), 'groups');
    check(h.includes('data-pick="autoLength" disabled') && (h.match(/aria-pressed=/g) || []).length === 4, 'controls');
    perm.canChange = true; perm.live = [{id:'eye', text:'Full'}]; permRecent = true; h = draw();
    check(h.includes(S.permAllOff) && h.includes('&lt;test&gt;') && !h.includes('data-pick="autoLength" disabled'), 'live and recent');
    permAI = 'a'; h = draw();
    check((h.match(/role="switch"/g) || []).length === 2 && h.includes(' disabled') && h.includes('—') &&
      h.includes(S.permLocked) && h.includes('>Ask</button>') && h.includes('&lt;private&gt;'), 'AI detail');
    permError({}); h = draw();
    check(h.includes(S.offline) && !permWritable() && (h.match(/ disabled/g) || []).length === 5, 'offline');
    permOffline = ''; permError({status:403, data:{pair:true}});
    check(!perm.canChange && draw().includes(S.permPair), 'pair again');
    })();
    """
    let js = Process(), input = Pipe()
    js.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    js.arguments = ["-l", "JavaScript", "-"]
    js.standardInput = input
    do {
        try js.run()
        try input.fileHandleForWriting.write(contentsOf: Data(exercise.utf8))
        try input.fileHandleForWriting.close()
        js.waitUntilExit()
        expect(js.terminationStatus == 0, "phone permissions: page parses and renders permissions")
    } catch { expect(false, "phone permissions: JavaScript check failed \(error)") }
}
