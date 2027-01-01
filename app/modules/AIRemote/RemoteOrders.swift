import Foundation
import AILocalization

// A coordinator chat's open orders on the phone page, matching the Mac dock (OrderDockRows / OpenRoomDock):
// a collapsed one-line bar above the message box ("지시 6 · 실행 2 · 대기 4 ▾"), opening a scrollable bottom sheet
// capped at ~60% of the viewport height. Rows are read-only here (step C makes them tappable to open the room).
// Injected into RemotePage's template alongside RemoteGoal; RemotePage calls ordersFrom(data) in renderChat
// and ordersFrom(null) when leaving a chat.
enum RemoteOrders {
    static func pageHead() -> String { style }

    static func pageScript() -> String {
        let strings: [String: String] = [
            "label": L("진행 중인 지시 보기", "Show running orders"),
            "summary": L("지시 {t} · 실행 {r} · 대기 {w}", "Orders {t} · running {r} · waiting {w}"),
            "waiting": L("#{id} 대기", "#{id} waiting"),
            "waitingAfter": L("#{id} 대기 · {after} 끝나면", "#{id} waiting · after {after}"),
            "minutes": L("{m}분", "{m} min"),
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
    #sheet:has(.osheet) #sheetBody { display:flex; flex-direction:column; flex:1; min-height:0; overflow:hidden; }
    .osheet { display:flex; flex-direction:column; flex:1; min-height:0; overflow:hidden; }
    .osheet .ohead { flex:none; padding-bottom:8px; border-bottom:1px solid var(--line); }
    .osheet .ohead h3 { font-size:16px; }
    .osheet .olist { flex:1; min-height:0; overflow-y:auto; -webkit-overflow-scrolling:touch; overscroll-behavior-y:contain; padding-top:2px; }
    .osheet .orow { display:flex; align-items:flex-start; gap:8px; padding:10px 2px; border-bottom:1px solid var(--line); }
    .osheet .orow:last-child { border-bottom:0; }
    .osheet .orow .odot { flex:none; width:8px; height:8px; border-radius:50%; margin-top:6px; background:var(--dim); }
    .osheet .orow.o-running .odot { background:var(--accent); }
    .osheet .orow .obody { flex:1; min-width:0; }
    .osheet .orow .otitle { font-size:14px; font-weight:600; line-height:1.35; overflow-wrap:anywhere; word-break:keep-all; }
    .osheet .orow .ometa { margin-top:2px; font-size:13px; color:var(--dim); line-height:1.35; overflow-wrap:anywhere; word-break:keep-all; font-variant-numeric:tabular-nums; }
    .osheet .orow .oprompt { margin-top:3px; font-size:12px; color:var(--dim); line-height:1.35; overflow:hidden; overflow-wrap:anywhere; word-break:keep-all;
      display:-webkit-box; -webkit-line-clamp:2; -webkit-box-orient:vertical; }
    </style>
    """

    static let script = #"""
    // Coordinator open orders (RemoteOrders.swift).
    const ORDER_S = __ORDER_STRINGS__;
    let ordersNow = [], ordersSig = '';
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
      return '<div class="orow ' + cls + '" data-order-id="' + esc(r.id) + '" data-room="' + esc(r.room || '') + '">' +
        '<span class="odot" aria-hidden="true"></span><div class="obody">' +
        '<div class="otitle">' + esc(orderHead(r)) + '</div>' +
        (detail ? '<div class="ometa">' + esc(detail) + '</div>' : '') +
        (prompt ? '<div class="oprompt">' + esc(prompt) + '</div>' : '') +
        '</div></div>';
    }
    // Collapsed bar above the message box (before #queueBar); hidden when the chat has no open orders.
    function ordersFrom(data) {
      let bar = $('ordersBar');
      if (!bar) {
        bar = document.createElement('button'); bar.id = 'ordersBar'; bar.type = 'button';
        bar.setAttribute('aria-haspopup', 'dialog'); bar.setAttribute('aria-label', ORDER_S.label);
        bar.onclick = ordersSheet; ($('goalBar') || $('queueBar')).before(bar);
      }
      const rows = data && Array.isArray(data.orders) ? data.orders : [];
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
      sheetItem = null; sheetMenu = null; opinion = null;
      $('sheetBody').innerHTML = '<div class="osheet"><div class="ohead"><h3>' + esc(ordersSummary(ordersNow)) + '</h3></div>' +
        '<div class="olist">' + ordersNow.map(orderRowHtml).join('') + '</div></div>';
      const next = $('sheetBody').querySelector('.osheet .olist');
      if (next) next.scrollTop = again ? top : 0;
      $('sheet').scrollTop = 0;
      sheetShow(true);
    }
    """#
}
