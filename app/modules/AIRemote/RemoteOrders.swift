import Foundation
import AILocalization

// A coordinator chat's open orders on the phone page, matching the Mac dock (OrderDockRows / OpenRoomDock):
// a collapsed one-line bar above the message box ("지시 6 · 실행 2 · 대기 4 ▾"), opening a scrollable bottom sheet
// capped at ~60% of the viewport height. Tapping an order row opens a read-only sheet with that blank room's posts
// rendered through the page's existing Markdown renderer, newest at the bottom, refreshed on the chat's polling cycle.
// Injected into RemotePage's template alongside RemoteGoal; RemotePage calls ordersFrom(data) in renderChat
// (null when leaving a chat), roomReset() when the sheet closes, and loadOpenRoom() on each chat poll.
enum RemoteOrders {
    static func pageHead() -> String { style }

    static func pageScript() -> String {
        let strings: [String: String] = [
            "label": L("진행 중인 지시 보기", "Show running orders"),
            "summary": L("지시 {t} · 실행 {r} · 대기 {w}", "Orders {t} · running {r} · waiting {w}"),
            "waiting": L("#{id} 대기", "#{id} waiting"),
            "waitingAfter": L("#{id} 대기 · {after} 끝나면", "#{id} waiting · after {after}"),
            "minutes": L("{m}분", "{m} min"),
            "backOrders": L("지시", "Orders"),
            "close": L("닫기", "Close"),
            "readOnly": L("읽기 전용", "Read only"),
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
    // Coordinator open orders and read-only blank room sheet (RemoteOrders.swift).
    const ORDER_S = __ORDER_STRINGS__;
    let ordersNow = [], ordersSig = '', roomOpen = null, roomSig = '', roomReq = 0;
    function roomReset() { roomOpen = null; roomSig = ''; roomReq++; }
    function ordersSummary(rows) {
      const running = rows.filter(r => r.state === 'running').length;
      return ORDER_S.summary.replace('{t}', rows.length).replace('{r}', running).replace('{w}', rows.length - running);
    }
    function orderHead(r) {
      if (r.state === 'waiting') {
        const after = (r.after || []).map(n => '#' + n).join(', ');
        return (after ? ORDER_S.waitingAfter.replace('{after}', after) : ORDER_S.waiting).replace('{id}', r.id);
      }
      return '#' + r.id + ' ' + (r.room ? r.room + ' ' : '') + (r.title || '');
    }
    function orderDetail(r) {
      if (r.state === 'waiting') return (r.room ? r.room + ' ' : '') + (r.title || '');
      return [r.who || '', r.tool || '', r.minutes != null ? ORDER_S.minutes.replace('{m}', r.minutes) : ''].filter(Boolean).join(' · ');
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
        ordersNow = []; ordersSig = ''; bar.className = 'hidden';
        if (sheetOpen && $('sheetBody').querySelector('.osheet, .rsheet')) sheetShow(false);
        else roomReset();
        return;
      }
      const rows = Array.isArray(data.orders) ? data.orders : [];
      const mine = sheetOpen && !!$('sheetBody').querySelector('.osheet');
      ordersNow = rows;
      if (!rows.length) { bar.className = 'hidden'; ordersSig = ''; if (mine) sheetShow(false); return; }
      const sig = stable(rows);
      if (sig === ordersSig) return;
      ordersSig = sig;
      const running = rows.filter(r => r.state === 'running').length;
      bar.className = '';
      bar.innerHTML = '<span class="odot' + (running ? ' running' : '') + '" aria-hidden="true"></span>' +
        '<span class="oline">' + esc(ordersSummary(rows)) + '</span> <span class="ochev" aria-hidden="true">▾</span>';
      if (mine) ordersSheet();
    }
    // Bottom sheet listing every open order (running first, then waiting in dependency order).
    function ordersSheet() {
      if (!ordersNow.length) return;
      const list = $('sheetBody').querySelector('.osheet .olist');
      const again = sheetOpen && !!list, top = list ? list.scrollTop : 0;
      roomReset();
      sheetItem = null; sheetMenu = null; opinion = null;
      $('sheetBody').innerHTML = '<div class="osheet"><div class="ohead"><h3>' + esc(ordersSummary(ordersNow)) + '</h3></div>' +
        '<div class="olist">' + ordersNow.map(orderRowHtml).join('') + '</div></div>';
      const next = $('sheetBody').querySelector('.osheet .olist');
      if (next) next.scrollTop = again ? top : 0;
      $('sheet').scrollTop = 0;
      sheetShow(true);
    }
    // Read-only blank room sheet: posts rendered as Markdown, newest at bottom, refreshed on loadChat()'s poll cycle.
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
        '</div>' +
        '<div class="md">' + markdown(p.text || '') + '</div>' +
        (p.more ? '<div class="rmore">' + esc(ORDER_S.postMore) + '</div>' : '') +
        '</div>';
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
        '<div class="rsub">' + esc(ORDER_S.readOnly) + '</div></div>' +
        '<div class="rlist"><div class="rnote">' + esc(ORDER_S.loadingRoom) + '</div></div></div>';
      $('sheet').scrollTop = 0;
      sheetShow(true);
      loadOpenRoom(true);
    }
    function renderOpenRoom(data, first) {
      const box = $('sheetBody').querySelector('.rsheet');
      if (!sheetOpen || !roomOpen || !box) return;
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
        sub.innerHTML = (workText ? '<span class="spin" aria-hidden="true"></span><span>' + esc(workText + ' · ' + ORDER_S.readOnly) + '</span>' : esc(ORDER_S.readOnly));
      }
      const posts = Array.isArray(data.posts) ? data.posts : [];
      let html = '';
      if (data.omitted > 0) html += '<div class="romit">' + esc(ORDER_S.omitted.replace('{n}', data.omitted)) + '</div>';
      if (posts.length) html += posts.map(roomPostHtml).join('');
      else html += '<div class="rnote">' + esc(ORDER_S.emptyRoom) + '</div>';
      if (working.length) html += '<div class="rwork"><span class="spin" aria-hidden="true"></span><span>' + esc(ORDER_S.working.replace('{who}', working.join(', '))) + '</span></div>';
      list.innerHTML = html;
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
      const row = e.target.closest('button.orow[data-open-room]');
      if (row) { e.preventDefault(); openRoomSheet(row.dataset.openRoom, row.dataset.roomTitle); return; }
      if (e.target.closest('[data-room-back]')) { e.preventDefault(); if (ordersNow.length) ordersSheet(); else sheetShow(false); return; }
      if (e.target.closest('[data-room-close]')) { e.preventDefault(); sheetShow(false); return; }
      if (e.target.closest('.rsheet .md .ccopy, .rsheet .md .cshare, .rsheet .md .cmore')) turnClick(e);
    });
    """#
}
