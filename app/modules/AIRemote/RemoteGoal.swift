import Foundation
import AILocalization

// The chat's goal on the phone page, as the Mac's goal card (GoalDock) and each answer's steps (WorkPlanView, GoalTurnLine):
// a one-line strip above the message box, a sheet with every item's whole text on a tap (a phone has no hover help), and one
// folded line of steps above an answer. View only for now: pausing, going on and ending stay on the Mac's card.
// Put into RemotePage's template like RemotePush (pageHead at <!--__PUSHHEAD__-->, pageScript at //__PUSH__). The script uses
// the page's $, esc, stable, sheetShow, sheetOpen, sheetItem, sheetMenu and opinion; RemotePage calls goalFrom(data) in
// renderChat (null when another chat opens) and stepsHtml(t) in renderTurn. Data: RemoteChats.chat's "goal" and each turn's
// first row's goalNote, plan, planNote and live. A time still running comes as its start and is counted here each second.
enum RemoteGoal {
    static func pageHead() -> String { style }

    static func pageScript() -> String {
        let strings: [String: String] = [
            "goal": L("Goal 체크리스트 보기", "Show the goal's checklist"),
            "todo": L("TODO 체크리스트", "TODO checklist"),
            "macOnly": L("멈추기·계속·끝내기는 Mac의 Goal 카드에서 해요.", "Pause, go on and end are on the Mac's goal card."),
            "thisTurn": L("이 턴: ", "This turn: "),
            "logged": L("(작업 기록 {n}개)", "({n} logged steps)"),
            "steps": L("작업 {d}/{n}", "Steps {d}/{n}"),
            "changed": L("바뀐 이유: ", "Changed: "),
        ]
        let json = String(data: (try? JSONSerialization.data(withJSONObject: strings, options: [.sortedKeys])) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        return script.replacingOccurrences(of: "__GOAL_STRINGS__", with: json)
    }

    static let style = """
    <style>
    #goalBar { position:relative; display:flex; align-items:center; gap:8px; width:100%; margin:0 0 8px; padding:9px 12px 11px; overflow:hidden;
      border:1px solid var(--line); border-radius:14px; background:color-mix(in srgb, var(--accent) 8%, var(--box)); font-size:14px; text-align:left; }
    #goalBar .gicon { color:var(--accent); flex:none; }
    #goalBar b { flex:none; font-variant-numeric:tabular-nums; }
    #goalBar .gline { flex:1; min-width:0; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
    #goalBar .gchev { color:var(--dim); flex:none; font-size:17px; line-height:1; }
    #goalBar .gprog { position:absolute; left:0; bottom:0; height:3px; background:var(--accent); }
    #goalBar.g-waiting { background:color-mix(in srgb, var(--warn) 12%, var(--box)); }
    #goalBar.g-waiting .gicon, #goalBar.g-waiting .gline { color:var(--warn); }
    #goalBar.g-error { background:color-mix(in srgb, var(--red) 10%, var(--box)); }
    #goalBar.g-error .gicon, #goalBar.g-error .gline { color:var(--red); }
    #goalBar.g-paused .gicon, #goalBar.g-paused .gline { color:var(--dim); }
    .gtime { flex:none; color:var(--dim); font-size:13px; font-variant-numeric:tabular-nums; }
    .grow { display:flex; gap:8px; align-items:baseline; padding:6px 0; font-size:15px; }
    .grow .gmark { flex:none; width:14px; text-align:center; color:var(--dim); }
    .grow.g-done .gmark { color:#34c759; } .grow.g-doing .gmark { color:var(--accent); } .grow.g-blocked .gmark { color:var(--warn); }
    .grow .gtext { flex:1; min-width:0; overflow-wrap:anywhere; word-break:keep-all; }
    .grow.g-done .gtext, .grow.g-skipped .gtext { color:var(--dim); } .grow.g-skipped .gtext { text-decoration:line-through; }
    .grow small { display:block; margin-top:2px; color:var(--dim); font-size:13px; white-space:pre-wrap; text-decoration:none; }
    .grow.g-blocked small.gwhy { color:var(--warn); }
    .gsheet .grow.g-doing { margin:0 -8px; padding:6px 8px; border-radius:10px; background:color-mix(in srgb, var(--accent) 10%, transparent); }
    .gfoot { margin-top:12px; color:var(--dim); font-size:12px; }
    .steps { margin:6px 0 4px; border:1px solid var(--line); border-radius:12px; color:var(--dim); }
    .steps .shead { display:flex; align-items:center; gap:6px; width:100%; border:0; background:none; color:inherit; padding:8px 10px; font-size:14px; text-align:left; }
    .steps .shead .stext { flex:1; min-width:0; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
    .steps .schev { flex:none; display:inline-block; transition:transform .15s; } .steps.open .schev { transform:rotate(90deg); }
    .steps .shead:disabled .schev { visibility:hidden; }
    .steps .slist { display:none; padding:0 10px 6px; color:var(--text); } .steps.open .slist { display:block; }
    .steps .grow { padding:4px 0; font-size:14px; }
    .steps .snote { display:block; padding-top:2px; color:var(--dim); font-size:12px; }
    </style>
    """

    static let script = #"""
    // The goal (RemoteGoal.swift).
    const GOAL_S = __GOAL_STRINGS__, GOAL_MARK = { done:'✓', doing:'●', todo:'○', blocked:'!', skipped:'–' };
    let goalNow = null, goalSig = '';
    const stepsOpen = new Set();   // turn keys whose steps are unfolded (a turn is redrawn on every change)
    function goalClock(s) {
      s = Math.max(0, Math.floor(s));
      const two = n => String(n).padStart(2, '0'), h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60;
      return h ? h + ':' + two(m) + ':' + two(s % 60) : m + ':' + two(s % 60);
    }
    // Ended: its fixed time. Running: counted here from its start (goalTick), so the chat's body stays the same between polls.
    function goalTime(time, since) {
      return time ? '<span class="gtime">' + esc(time) + '</span>' : since ? '<span class="gtime" data-clock="' + (+since) + '"></span>' : '';
    }
    function goalTick() {
      const now = Date.now() / 1000;
      document.querySelectorAll('[data-clock]').forEach(e => { e.textContent = goalClock(now - +e.dataset.clock); });
    }
    setInterval(goalTick, 1000);
    function goalRow(i, sub) {
      const notes = (i.notes || []).map((n, k) => '<small' + (k === 0 && i.state === 'blocked' ? ' class="gwhy"' : '') + '>' + esc(n) + '</small>').join('');
      return '<div class="grow g-' + esc(i.state) + '"><span class="gmark">' + (GOAL_MARK[i.state] || '') + '</span><div class="gtext">' +
        esc(i.id != null ? '#' + i.id + ' ' + i.text : i.text) + notes +
        (sub ? '<small>' + esc(sub.text) + ' ' + goalTime(null, sub.since) + '</small>' : '') + '</div>' + goalTime(i.time, i.since) + '</div>';
    }
    // The strip right above the message box (made here, before the queue bar): count, why it waits or the item in progress.
    function goalFrom(data) {
      let bar = $('goalBar');
      if (!bar) {
        bar = document.createElement('button'); bar.id = 'goalBar'; bar.type = 'button';
        bar.setAttribute('aria-haspopup', 'dialog'); bar.setAttribute('aria-label', GOAL_S.goal);
        bar.onclick = goalSheet; $('queueBar').before(bar);
      }
      const g = data && data.goal, mine = sheetOpen && $('sheetBody').querySelector('.gsheet');
      goalNow = g || null;
      if (!g) { bar.className = 'hidden'; goalSig = ''; if (mine) sheetShow(false); return; }
      const sig = stable(g);
      if (sig === goalSig) return;
      goalSig = sig;
      const doing = g.items.find(i => i.state === 'doing');
      const line = g.state || (doing ? '#' + doing.id + ' ' + doing.text + (g.sub ? ' · ' + g.sub.text : '') : g.title);
      bar.className = 'g-' + g.phase;
      bar.innerHTML = '<span class="gicon">◎</span><b>' + g.done + '/' + g.total + '</b><span class="gline">' + esc(line) + '</span>' +
        (g.phase === 'running' && doing ? goalTime(doing.time, doing.since) : '') + '<span class="gchev">›</span>' +
        '<span class="gprog" style="width:' + (g.total ? Math.round(100 * g.done / g.total) : 0) + '%"></span>';
      if (mine) goalSheet();
      goalTick();
    }
    // Every item's whole text, what the user must do and what shows it done: the Mac's hover help, on a tap.
    function goalSheet() {
      const g = goalNow;
      if (!g) return;
      const again = sheetOpen && $('sheetBody').querySelector('.gsheet'), top = $('sheet').scrollTop;
      sheetItem = null; sheetMenu = null; opinion = null;
      const doing = g.items.find(i => i.state === 'doing');
      $('sheetBody').innerHTML = '<div class="gsheet"><h3>' + esc(g.title) + '</h3><div class="ssub' + (g.phase === 'error' ? ' red' : '') + '">' +
        esc([g.done + '/' + g.total, g.todo ? GOAL_S.todo : '', g.state || ''].filter(Boolean).join(' · ')) + '</div>' +
        g.items.map(i => goalRow(i, doing && i.id === doing.id ? g.sub : null)).join('') + '<div class="gfoot">' + esc(GOAL_S.macOnly) + '</div></div>';
      $('sheet').scrollTop = again ? top : 0;
      sheetShow(true);
      goalTick();
    }
    // Above an answer: a Goal turn's line (what it did to the goal) or "Steps 2/5 · the step now"; tapped, the line whole and every
    // step. The step shown is the last in progress (an app step such as the review comes last), as the Mac and the goal strip.
    function stepsHtml(t) {
      const plan = t.plan || [];
      if (!t.goalNote && !plan.length) return '';
      const done = plan.filter(s => s.status === 'done').length, now = plan.findLast(s => s.status === 'doing') || plan.find(s => s.status === 'blocked');
      const head = t.goalNote ? GOAL_S.thisTurn + t.goalNote + (plan.length ? ' ' + GOAL_S.logged.replace('{n}', plan.length) : '')
        : GOAL_S.steps.replace('{d}', done).replace('{n}', plan.length) + (t.live && now ? ' · ' + now.text + (now.status === 'doing' && now.sub ? ' · ' + now.sub : '') : '');
      return '<div class="steps' + (stepsOpen.has(t.key) ? ' open' : '') + '" data-steps="' + esc(t.key || '') + '"><button type="button" class="shead"' +
        (plan.length || t.goalNote ? '' : ' disabled') + '><span class="schev">›</span><span class="stext">' + esc(head) + '</span></button><div class="slist">' +
        (t.goalNote ? '<small class="snote">' + esc(GOAL_S.thisTurn + t.goalNote) + '</small>' : '') +
        plan.map(s => goalRow({ text:s.text, state:s.status, time:s.time, since:s.since }, s.sub ? { text:s.sub, since:s.subSince } : null)).join('') +
        (t.planNote ? '<small class="snote">' + esc(GOAL_S.changed + t.planNote) + '</small>' : '') + '</div></div>';
    }
    document.addEventListener('click', e => {
      const head = e.target.closest('.steps .shead');
      if (!head) return;
      const box = head.parentNode;
      if (box.classList.toggle('open')) stepsOpen.add(box.dataset.steps); else stepsOpen.delete(box.dataset.steps);
      goalTick();
    });
    """#
}
