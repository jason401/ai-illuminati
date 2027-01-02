import Foundation
import AILocalization

// A coordinator chat's open orders on the phone page, matching the Mac dock (OrderDockRows / OpenRoomDock):
// a collapsed one-line bar above the message box ("지시 6 · 실행 2 · 대기 4 ▾"), opening a scrollable bottom sheet
// capped at ~60% of the viewport height. Tapping an order row opens a sheet with that blank room's posts
// rendered through the page's existing Markdown renderer, newest at the bottom, refreshed on the chat's polling cycle.
// Injected into RemotePage's template alongside RemoteGoal; RemotePage calls ordersFrom(data) in renderChat
// (null when leaving a chat), roomReset() when the sheet closes, and loadOpenRoom() on each chat poll.
enum RemoteOrders {
    static func pageHead() -> String { style }

    static func pageScript() -> String {
        let strings: [String: String] = [
            "label": L("진행 중인 지시 보기", "Show running orders"),
            "summary": L("지시 {t} · 실행 {r} · 대기 {w}", "Orders {t} · running {r} · waiting {w}"),
            "waiting": L("대기", "waiting"),
            "waitingAfter": L("대기 · {after} 끝나면", "waiting · after {after}"),
            "minutes": L("{m}분", "{m} min"),
            "backOrders": L("지시", "Orders"),
            "close": L("닫기", "Close"),
            "coordinator": L("코디네이터", "Coordinator"),
            "direct": L("바로 지시 · ", "Direct order · "),
            "tier": L("단계 변경", "Change tier"),
            "autoTier": L("난이도 자동", "Auto tier"),
            "working": L("{who} 작업 중", "{who} working"),
            "emptyRoom": L("아직 글이 없어요.", "No posts yet."),
            "loadingRoom": L("불러오는 중…", "Loading…"),
            "omitted": L("앞의 글 {n}개는 생략됐어요.", "{n} earlier posts omitted."),
            "orderTag": L("지시 #{n}", "Order #{n}"),
            "failed": L("실패", "failed"),
            "postMore": L("내용이 길어 일부만 표시했어요 · 전체는 Mac에서 보기", "Truncated · see full post on Mac"),
        ]
        let json = String(data: (try? JSONSerialization.data(withJSONObject: strings, options: [.sortedKeys])) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        return script.replacingOccurrences(of: "__ORDER_STRINGS__", with: json)
    }

    static let style = """
    <style>
    #ordersBar { display:flex; align-items:center; gap:8px; width:100%; margin:0 0 8px; padding:9px 12px; overflow:hidden;
      border:1px solid var(--line); border-radius:14px; background:color-mix(in srgb, var(--accent) 8%, var(--box)); font-size:14px; text-align:left; }
    #ordersBar:active { background:color-mix(in srgb, var(--accent) 14%, var(--box)); }
    #ordersBar .odot { flex:none; width:8px; height:8px; border-radius:50%; background:var(--dim); }
    #ordersBar .odot.running { background:var(--accent); }
    #ordersBar .oline { flex:1; min-width:0; font-weight:600; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; font-variant-numeric:tabular-nums; }
    #ordersBar .ochev { flex:none; color:var(--dim); font-size:14px; line-height:1; }
    #sheet:has(.osheet) { max-height:60vh; max-height:60dvh; display:flex; flex-direction:column; overflow:hidden; }
    #sheet:has(.rsheet) { max-height:82vh; max-height:82dvh; display:flex; flex-direction:column; overflow:hidden; }
    #sheet:has(.osheet) #sheetBody, #sheet:has(.rsheet) #sheetBody { display:flex; flex-direction:column; flex:1; min-height:0; overflow:hidden; }
    .osheet, .rsheet { display:flex; flex-direction:column; flex:1; min-height:0; overflow:hidden; }
    .osheet .ohead, .rsheet .rhead { flex:none; padding-bottom:8px; border-bottom:1px solid var(--line); }
    .osheet .ohead h3 { font-size:16px; }
    .osheet .oplan { flex:none; padding:8px 4px; border-bottom:1px solid var(--line); font-size:13px; line-height:1.4; font-variant-numeric:tabular-nums; }
    .osheet .oplan .ophead { font-weight:600; overflow-wrap:anywhere; word-break:keep-all; }
    .osheet .oplan .opline { color:var(--dim); overflow-wrap:anywhere; word-break:keep-all; }
    .osheet .oplan .opchange { margin-top:4px; padding:3px 8px; border-radius:8px; background:color-mix(in srgb, #f5c542 18%, transparent); color:#b8860b; font-size:12px; }
    .osheet .olist { flex:1; min-height:0; overflow-y:auto; -webkit-overflow-scrolling:touch; overscroll-behavior-y:contain; padding-top:2px; }
    .osheet .orow { display:flex; align-items:flex-start; gap:8px; width:100%; padding:10px 4px; border:0; border-bottom:1px solid var(--line);
      background:none; text-align:left; }
    .osheet button.orow { cursor:pointer; }
    .osheet button.orow:active { background:var(--press); border-radius:10px; }
    .osheet .orow:last-child { border-bottom:0; }
    .osheet .orow .odot { flex:none; width:8px; height:8px; border-radius:50%; margin-top:6px; background:var(--dim); }
    .osheet .orow.o-running .odot { background:var(--accent); }
    .osheet .orow .obody { flex:1; min-width:0; }
    .osheet .orow .otitle { font-size:14px; font-weight:600; line-height:1.35; overflow-wrap:anywhere; word-break:keep-all; }
    .osheet .orow .ometa { margin-top:2px; font-size:13px; color:var(--dim); line-height:1.35; overflow-wrap:anywhere; word-break:keep-all; font-variant-numeric:tabular-nums; }
    .osheet .orow .oprompt { margin-top:3px; font-size:12px; color:var(--dim); line-height:1.35; overflow:hidden; overflow-wrap:anywhere; word-break:keep-all;
      display:-webkit-box; -webkit-line-clamp:2; -webkit-box-orient:vertical; }
    .osheet .orow .ochev { flex:none; align-self:center; color:var(--dim); font-size:18px; line-height:1; padding-left:2px; }
    .rsheet .rbar { display:flex; align-items:center; gap:6px; }
    .rsheet .rbar h3 { flex:1; min-width:0; font-size:16px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
    .rsheet .rbtn { flex:none; border:0; background:none; color:var(--accent); font-size:15px; padding:4px 4px; min-height:34px; cursor:pointer; }
    .rsheet .rbtn:active { opacity:.6; }
    .rsheet .rsub { display:flex; align-items:center; gap:6px; margin-top:3px; font-size:12px; color:var(--dim); overflow-wrap:anywhere; word-break:keep-all; }
    .rinput {border-top:1px solid var(--fill);padding-top:6px}
    .rinput textarea {display:block;box-sizing:border-box;width:100%;background:var(--fill);border:0;color:var(--text);font:inherit;border-radius:12px;padding:8px;resize:none}
    .rinput select {min-width:0;max-width:70%;font:inherit;color:var(--text);background:var(--box)}
    .rinput form {display:flex;align-items:center;justify-content:space-between}
    .rsheet .rlist { flex:1; min-height:0; overflow-y:auto; -webkit-overflow-scrolling:touch; overscroll-behavior-y:contain; padding:10px 0 4px; }
    .rsheet .rnote { color:var(--dim); text-align:center; padding:28px 12px; font-size:14px; line-height:1.5; }
    .rsheet .rnote.rerr { color:var(--red); }
    .rsheet .romit { color:var(--dim); text-align:center; font-size:12px; margin:0 0 12px; }
    .rsheet .rpost { margin:0 0 14px; overflow-wrap:anywhere; }
    .rsheet .rpost:last-child { margin-bottom:4px; }
    .rsheet .rpost.r-box { background:var(--fill); border-radius:12px; padding:10px 12px; }
    .rsheet .rphead { display:flex; align-items:center; flex-wrap:wrap; gap:5px; font-size:12px; color:var(--dim); margin-bottom:5px; }
    .rsheet .rphead b { color:var(--text); font-size:13px; font-weight:600; }
    .rsheet .rphead .rfail { color:var(--red); font-weight:600; }
    .rsheet .rphead .rtime { margin-left:auto; font-variant-numeric:tabular-nums; }
    .rsheet .md { font-size:14.5px; line-height:1.55; }
    .rsheet .md .chead { top:0; }
    .rsheet .rmore { margin-top:6px; font-size:12px; color:var(--dim); }
    .rsheet .rwork { display:flex; align-items:center; gap:8px; padding:6px 2px 2px; font-size:13px; color:var(--dim); }
    </style>
    """

    static let script = #"""
    // Coordinator open orders and blank room sheet (RemoteOrders.swift).
    const ORDER_S = __ORDER_STRINGS__;
    let ordersNow = [], planNow = null, ordersSig = '', roomOpen = null, roomSig = '', roomReq = 0;
    function roomReset() { roomOpen = null; roomSig = ''; roomReq++; }
    function ordersSummary(rows) {
      const running = rows.filter(r => r.state === 'running').length;
      return ORDER_S.summary.replace('{t}', rows.length).replace('{r}', running).replace('{w}', rows.length - running);
    }
    // As the Mac dock (OrderDockRows.head/detail): the title first, "#1 · R1" and who or what it waits for under it.
    function orderHead(r) { return r.title || ''; }
    function orderDetail(r) {
      const place = [r.tag || '#' + r.id, r.roomTag || r.room || ''];
      if (r.state === 'waiting') {
        const after = (r.afterTags || (r.after || []).map(n => '#' + n)).join(', ');
        return place.concat([after ? ORDER_S.waitingAfter.replace('{after}', after) : ORDER_S.waiting]).filter(Boolean).join(' · ');
      }
      return place.concat([r.who || '', r.tool || '', r.minutes != null ? ORDER_S.minutes.replace('{m}', r.minutes) : '']).filter(Boolean).join(' · ');
    }
    // The merge plan (Mac: MergePlanRows.remote): one text line per batch and the newest plan change, already in the user's language.
    function planHtml(plan) {
      if (!plan || !Array.isArray(plan.lines) || !plan.lines.length) return '';
      return '<div class="oplan"><div class="ophead">' + esc(plan.header || '') + '</div>' +
        plan.lines.map(l => '<div class="opline">' + esc(l) + '</div>').join('') +
        (plan.change ? '<div class="opchange">' + esc(plan.change) + '</div>' : '') + '</div>';
    }
    function orderPrompt(text) {
      const flat = String(text || '').replace(/\s+/g, ' ').trim();
      return flat.length > 300 ? flat.slice(0, 299) + '…' : flat;
    }
    function orderRowHtml(r) {
      const detail = orderDetail(r), prompt = orderPrompt(r.prompt);
      const cls = r.state === 'waiting' ? 'o-waiting' : 'o-running';
      const inner = '<span class="odot" aria-hidden="true"></span><div class="obody">' +
        '<div class="otitle">' + esc(orderHead(r)) + '</div>' +
        (r.tierLabel ? '<div class="ometa">' + esc(r.tierLabel) + '</div>' : '') +
        (detail ? '<div class="ometa">' + esc(detail) + '</div>' : '') +
        (prompt ? '<div class="oprompt">' + esc(prompt) + '</div>' : '') + '</div>';
      if (r.room) {
        const roomLabel = r.room + (r.roomTitle ? ' ' + r.roomTitle : '');
        return '<button type="button" class="orow ' + cls + '" data-order-id="' + esc(r.id) + '" data-room="' + esc(r.room) +
          '" data-open-room="' + esc(r.room) + '" data-room-title="' + esc(roomLabel) + '">' + inner +
          '<span class="ochev" aria-hidden="true">›</span></button>';
      }
      return '<div class="orow ' + cls + '" data-order-id="' + esc(r.id) + '" data-room="">' + inner + '</div>';
    }
    // Collapsed bar above the message box (before #goalBar/#queueBar); hidden when the chat has no open orders.
    function ordersFrom(data) {
      let bar = $('ordersBar');
      if (!bar) {
        bar = document.createElement('button'); bar.id = 'ordersBar'; bar.type = 'button';
        bar.setAttribute('aria-haspopup', 'dialog'); bar.setAttribute('aria-label', ORDER_S.label);
        bar.onclick = ordersSheet; ($('goalBar') || $('queueBar')).before(bar);
      }
      if (!data) {
        ordersNow = []; planNow = null; ordersSig = ''; bar.className = 'hidden';
        if (sheetOpen && $('sheetBody').querySelector('.osheet, .rsheet')) sheetShow(false);
        else roomReset();
        return;
      }
      const rows = Array.isArray(data.orders) ? data.orders : [];
      const mine = sheetOpen && !!$('sheetBody').querySelector('.osheet');
      ordersNow = rows; planNow = data.mergePlan || null;
      if (!rows.length) { bar.className = 'hidden'; ordersSig = ''; if (mine) sheetShow(false); return; }
      const sig = stable([rows, planNow]);
      if (sig === ordersSig) return;
      ordersSig = sig;
      const running = rows.filter(r => r.state === 'running').length;
      bar.className = '';
      bar.innerHTML = '<span class="odot' + (running ? ' running' : '') + '" aria-hidden="true"></span>' +
        '<span class="oline">' + esc(ordersSummary(rows) + (rows.length === 1 && rows[0].tierLabel ? ' · ' + rows[0].tierLabel : '')) + '</span> <span class="ochev" aria-hidden="true">▾</span>';
      if (mine) ordersSheet();
    }
    // Bottom sheet listing every open order (running first, then waiting in dependency order).
    function ordersSheet() {
      if (!ordersNow.length) return;
      const list = $('sheetBody').querySelector('.osheet .olist');
      const again = sheetOpen && !!list, top = list ? list.scrollTop : 0;
      roomReset();
      sheetItem = null; sheetMenu = null; opinion = null;
      $('sheetBody').innerHTML = '<div class="osheet"><div class="ohead"><h3>' + esc(ordersSummary(ordersNow)) + '</h3></div>' + planHtml(planNow) +
        '<div class="olist">' + ordersNow.map(orderRowHtml).join('') + '</div></div>';
      const next = $('sheetBody').querySelector('.osheet .olist');
      if (next) next.scrollTop = again ? top : 0;
      $('sheet').scrollTop = 0;
      sheetShow(true);
    }
    // Blank room sheet: posts rendered as Markdown, newest at bottom, refreshed on loadChat()'s poll cycle.
    function tierOptions(min) {
      return '<option value="">' + esc(ORDER_S.autoTier) + '</option>' +
        [1,2,3,4].map(n => '<option' + (n < min ? ' disabled' : '') + '>T' + n + '</option>').join('');
    }
    function roomPostHtml(p) {
      const box = p.kind === 'order' || p.kind === 'tell' || p.kind === 'user';
      const tag = p.order != null ? (p.kind === 'order' ? ORDER_S.orderTag.replace('{n}', p.order) : '#' + p.order) : '';
      return '<div class="rpost' + (box ? ' r-box' : '') + '" data-post-id="' + esc(p.id) + '">' +
        '<div class="rphead">' +
        (p.color ? '<span class="aidot"' + colorStyle(p.color) + '></span>' : '') +
        '<b>' + esc(p.by || '') + '</b>' +
        (p.to ? '<span>→ ' + esc(p.to) + '</span>' : '') +
        (tag ? '<span>' + esc(tag) + '</span>' : '') +
        (p.failed ? '<span class="rfail">' + esc(ORDER_S.failed) + '</span>' : '') +
        (p.time ? '<span class="rtime">' + esc(p.time) + '</span>' : '') +
        '</div>' + (p.tierLabel ? '<details><summary>' + esc(p.tierLabel) + '</summary><div style="white-space:pre-wrap">' +
        esc(p.tierDetails || '') + '</div></details>' : '') +
        (p.tierFloor ? '<select class="rtier"><option selected disabled>' + esc(ORDER_S.tier) + '</option>' + tierOptions(p.tierFloor) + '</select>' : '') +
        quoteHTML(p.quotes) +
        '<div class="md">' + markdown(p.text || '') + '</div>' + replyButton(p.answer) +
        (p.more ? '<button class="rmore">' + esc(ORDER_S.postMore) + '</button>' : '') +
        '</div>';
    }
    const roomDrafts = new Map();
    function roomReply(ref) {
      if (!roomOpen?.draft) return;
      roomOpen.draft.ref = ref;
      const box = $('sheetBody').querySelector('.rinput');
      box.querySelector('.rquote').innerHTML = ref ? barHTML(ref, ref.key.split('.')[1]) : '';
      box.querySelector('textarea').focus();
    }
    function roomInput(data, box) {
      const target = roomOpen, id = data.id;
      if (target.draft) return;
      target.id = id;
      const draft = target.draft = roomDrafts.get(id) || {text:'',to:''};
      roomDrafts.set(id, draft);
      const input = document.createElement('div'); input.className = 'rinput';
      input.innerHTML = '<div class="rquote">' + (draft.ref ? barHTML(draft.ref, draft.ref.key.split('.')[1]) : '') +
        '</div><textarea rows="1" maxlength="20000" placeholder="' + esc(S.message) + '"></textarea>' +
        '<form><select><option value="">' + esc(ORDER_S.coordinator) + '</option>' +
        (data.recipients || []).map(r => '<option value="' + esc(r.id) + '">' + esc(ORDER_S.direct + r.name) + '</option>').join('') +
        '</select>' + (data.tiers ? '<select class="draftTier">' + tierOptions(1) + '</select>' : '') + '<button class="rbtn" type="submit">' + esc(S.send) + '</button></form>';
      box.append(input);
      const text = input.querySelector('textarea'), to = input.querySelector('select'), send = input.querySelector('button[type=submit]');
      text.value = draft.text; to.value = draft.to;
      text.oninput = () => draft.text = text.value;
      const tier = input.querySelector('.draftTier');
      if (tier) {
        tier.hidden = !draft.to; tier.value = draft.tier || '';
        tier.onchange = () => draft.tier = tier.value;
      }
      to.onchange = () => { draft.to = to.value; if (tier) tier.hidden = !draft.to; };
      input.querySelector('form').onsubmit = async e => {
        e.preventDefault();
        const value = draft.text, ref = draft.ref;
        if (!value.trim() || draft.busy || target !== roomOpen || chatId !== target.chat || to.selectedIndex < 0) return;
        send.disabled = draft.busy = true;
        try {
          await api('/api/chat/' + encodeURIComponent(target.chat) + '/room/' + encodeURIComponent(id) + '/send',
                    {text:value, to:draft.to, tier:draft.to ? draft.tier || '' : '', replyTo:replyPayload(ref)});
          draft.tier = ''; if (tier) tier.value = '';
          if (draft.text === value) draft.text = '';
          if (draft.ref === ref) draft.ref = null;
          if (roomOpen?.draft === draft) {
            $('sheetBody').querySelector('.rinput textarea').value = draft.text;
            roomReply(draft.ref); loadOpenRoom(true);
          }
        } catch (err) { alert(err.message); }
        finally { send.disabled = draft.busy = false; }
      };
    }
    function bindPosts(list, posts) {
      list.querySelectorAll('.rpost').forEach(el => {
        const p = posts.find(p => String(p.id) === el.dataset.postId);
        if (p) { el._answer = p.answer; el._text = p.text; }
        const tier = el.querySelector('.rtier'), target = roomOpen;
        if (tier && p && target) tier.onchange = async () => {
          if (roomOpen !== target || target.chat !== chatId) return;
          tier.disabled = true;
          try {
            await api('/api/chat/' + encodeURIComponent(target.chat) + '/room/' + encodeURIComponent(target.id) + '/send',
                      {changeTier:p.order, tier:tier.value});
            if (roomOpen === target) { target.full = null; roomSig = ''; loadOpenRoom(true); }
          } catch (err) { alert(err.message); }
          finally { tier.disabled = false; tier.selectedIndex = 0; }
        };
      });
    }
    async function visitPost(id) {
      const target = roomOpen, list = $('sheetBody').querySelector('.rlist');
      if (!target || !list) return;
      let el = [...list.querySelectorAll('.rpost')].find(e => e.dataset.postId === id);
      const top = list.scrollTop;
      if (!el || el.querySelector('.rmore')) {
        try {
          const data = await api('/api/chat/' + encodeURIComponent(target.chat) + '/room/' + encodeURIComponent(target.id) + '?post=' + encodeURIComponent(id));
          if (roomOpen !== target || !data.posts.length) return;
          target.full = data.posts[0]; roomSig = '';
          if (el) el.outerHTML = roomPostHtml(target.full); else list.insertAdjacentHTML('afterbegin', roomPostHtml(target.full));
          bindPosts(list, data.posts);
          el = [...list.querySelectorAll('.rpost')].find(e => e.dataset.postId === id);
        } catch (error) { alert(error.message); return; }
      }
      const b = document.createElement('button'); b.className = 'rbtn replyReturn'; b.textContent = S.replyBack;
      list.parentNode.querySelector('.replyReturn')?.remove();
      list.after(b);
      b.onclick = () => { b.remove(); list.scrollTop = top + (target.addedHeight || 0); };
      flashReply(el);
    }
    function openRoomSheet(roomKey, fallbackTitle) {
      if (!chatId || !roomKey) return;
      roomOpen = { chat: chatId, room: roomKey, title: fallbackTitle || roomKey };
      roomSig = '';
      sheetItem = null; sheetMenu = null; opinion = null;
      const back = ordersNow.length ? '<button type="button" class="rbtn" data-room-back="1">‹ ' + esc(ORDER_S.backOrders) + '</button>' : '';
      $('sheetBody').innerHTML = '<div class="rsheet" data-room="' + esc(roomKey) + '">' +
        '<div class="rhead"><div class="rbar">' + back + '<h3 class="rtitle">' + esc(roomOpen.title) + '</h3>' +
        '<button type="button" class="rbtn" data-room-close="1">' + esc(ORDER_S.close) + '</button></div>' +
        '<div class="rsub"></div></div>' +
        '<div class="rlist"><div class="rnote">' + esc(ORDER_S.loadingRoom) + '</div></div></div>';
      $('sheet').scrollTop = 0;
      sheetShow(true);
      loadOpenRoom(true);
    }
    function renderOpenRoom(data, first) {
      const box = $('sheetBody').querySelector('.rsheet');
      if (!sheetOpen || !roomOpen || !box) return;
      roomInput(data, box);
      const sig = stable(data);
      if (!first && sig === roomSig) return;
      const list = box.querySelector('.rlist');
      const atEnd = first || !roomSig || list.scrollHeight - list.scrollTop - list.clientHeight < 90;
      const prevTop = list.scrollTop;
      roomSig = sig;
      const title = box.querySelector('.rtitle'), sub = box.querySelector('.rsub');
      const working = Array.isArray(data.working) ? data.working.filter(Boolean) : [];
      if (title) title.textContent = data.name || data.title || roomOpen.title;
      if (sub) {
        const workText = working.length ? ORDER_S.working.replace('{who}', working.join(', ')) : '';
        sub.innerHTML = (workText ? '<span class="spin" aria-hidden="true"></span><span>' + esc(workText) + '</span>' : '');
      }
      const posts = Array.isArray(data.posts) ? data.posts.slice() : [];
      if (roomOpen.full) {
        const i = posts.findIndex(p => p.id === roomOpen.full.id);
        if (i < 0) posts.unshift(roomOpen.full); else posts[i] = roomOpen.full;
      }
      let html = '';
      if (data.omitted > 0) html += '<div class="romit">' + esc(ORDER_S.omitted.replace('{n}', data.omitted)) + '</div>';
      if (posts.length) html += posts.map(roomPostHtml).join('');
      else html += '<div class="rnote">' + esc(ORDER_S.emptyRoom) + '</div>';
      if (working.length) html += '<div class="rwork"><span class="spin" aria-hidden="true"></span><span>' + esc(ORDER_S.working.replace('{who}', working.join(', '))) + '</span></div>';
      list.innerHTML = html; bindPosts(list, posts);
      list.scrollTop = atEnd ? list.scrollHeight : prevTop;
    }
    function renderOpenRoomError(msg) {
      const box = $('sheetBody').querySelector('.rsheet');
      if (!sheetOpen || !roomOpen || !box) return;
      const list = box.querySelector('.rlist');
      if (list) list.innerHTML = '<div class="rnote rerr">' + esc(msg || S.offline) + '</div>';
      roomSig = '';
    }
    function loadOpenRoom(first) {
      if (!sheetOpen || !roomOpen || !chatId || roomOpen.chat !== chatId || !$('sheetBody').querySelector('.rsheet')) return Promise.resolve();
      const req = ++roomReq, target = roomOpen;
      return api('/api/chat/' + encodeURIComponent(target.chat) + '/room/' + encodeURIComponent(target.room)).then(data => {
        if (req !== roomReq || !sheetOpen || !roomOpen || roomOpen.chat !== target.chat || roomOpen.room !== target.room || !$('sheetBody').querySelector('.rsheet')) return;
        renderOpenRoom(data, !!first);
      }, err => {
        if (req !== roomReq || !sheetOpen || !roomOpen || roomOpen.chat !== target.chat || roomOpen.room !== target.room || !$('sheetBody').querySelector('.rsheet')) return;
        if (!roomSig) renderOpenRoomError(err && err.message || S.offline);
      });
    }
    $('sheet').addEventListener('click', e => {
      if (e.target.closest('.rmore')) { visitPost(e.target.closest('.rpost').dataset.postId); return; }
      const row = e.target.closest('button.orow[data-open-room]');
      if (row) { e.preventDefault(); openRoomSheet(row.dataset.openRoom, row.dataset.roomTitle); return; }
      if (e.target.closest('[data-room-back]')) { e.preventDefault(); if (ordersNow.length) ordersSheet(); else sheetShow(false); return; }
      if (e.target.closest('[data-room-close]')) { e.preventDefault(); sheetShow(false); return; }
      if (e.target.closest('.rsheet .md .ccopy, .rsheet .md .cshare, .rsheet .md .cmore')) turnClick(e);
    });
    """#
}
