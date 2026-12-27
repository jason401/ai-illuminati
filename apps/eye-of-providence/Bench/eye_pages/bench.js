// Eye practice pages (docs/EYE_SKYFALL_PLAN.md M5). Each page keeps its end state in localStorage["eye-bench:<page>"]
// (JSON) and at the end of its title, "<title> · EB|<page>|key=value;key=[a,b]", so a judge reads the result from the window title alone
// (judge.py). Pages load it in <head>, before their own script. No network and no accounts: everything a page needs is
// in this folder. A reload keeps the state;
// ?reset=1 clears it. ?selftest=<task> plays that eye_tasks task's solution (selftest/<task>.js) so the page and its judge
// can be checked in headless Chrome (test_eye_bench.py with EYE_BENCH_CHROME=1); the solutions stay out of the pages.
// The way of josh Skyfall's PilotTest/pages and Kamil Skyfall's pretend apps (end state written by the page), not their code.
(function () {
  const page = document.documentElement.dataset.page;
  const storeKey = 'eye-bench:' + page;
  const params = new URLSearchParams(location.search);
  let state = {};
  const name = document.title;
  try {
    if (params.has('reset')) localStorage.removeItem(storeKey);
    state = JSON.parse(localStorage.getItem(storeKey) || '{}') || {};
  } catch (e) { state = {}; }
  const esc = (v) => String(v).replace(/[|;=,%\[\]]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase().padStart(2, '0'));
  function save() {
    try { localStorage.setItem(storeKey, JSON.stringify(state)); } catch (e) {}
    document.title = name + ' · EB|' + page + '|' + Object.keys(state).sort().map((k) => {
      const v = state[k];
      return esc(k) + '=' + (Array.isArray(v) ? '[' + v.map(esc).join(',') + ']' : esc(v));
    }).join(';');
  }
  window.bench = {
    page,
    get: (key) => state[key],
    set(key, value) { state[key] = value; save(); },
    add(key, value) { const list = Array.isArray(state[key]) ? state[key] : []; if (!list.includes(value)) list.push(value); state[key] = list; save(); },
    drop(key, value) { const list = Array.isArray(state[key]) ? state[key] : []; state[key] = list.filter((v) => v !== value); save(); },
    // for selftests: type into a field the way a person does (value, then input and change events)
    type(el, text) { el.focus(); el.value = text; el.dispatchEvent(new Event('input', { bubbles: true })); el.dispatchEvent(new Event('change', { bubbles: true })); },
  };
  save();
  if (params.has('selftest')) {
    window.addEventListener('load', () => {
      const s = document.createElement('script'); s.src = 'selftest/' + params.get('selftest') + '.js'; document.body.appendChild(s);
    });
  }
})();
