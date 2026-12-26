"""Build the choice set from the same Chrome tab as the PNG, in DOM order."""
import base64
import json
from pathlib import Path
import string

from .browser import Browser

QUESTIONS = Path(__file__).with_name("questions.json")
IDS = string.ascii_uppercase + string.ascii_lowercase.replace("n", "")  # Skyfall reserves n for none
CONTROLS = r"""(() => {
  const controls = document.querySelectorAll('button,a,input,textarea,select,[role=button],[role=listitem]');
  const rows = [];
  for (const el of controls) {
    if (el.disabled || !el.getClientRects().length || getComputedStyle(el).visibility !== 'visible') continue;
    const box = el.getBoundingClientRect();
    const top = document.elementFromPoint(box.x + box.width/2, box.y + box.height/2);
    if (!top || !el.contains(top)) continue;
    const labels = Array.from(el.labels || []).map(item => item.innerText).join(' ');
    const label = el.getAttribute('aria-label') || labels || el.innerText || el.placeholder || el.value;
    if (!label) throw Error('Unlabelled control ' + el.outerHTML);
    const role = el.getAttribute('role') || el.type || el.tagName.toLowerCase();
    rows.push({role, label:label.replace(/\s+/g,' ').trim(), hit:target && el.matches(target)});
  }
  return rows;
})()"""


def build(folder, profile):
    questions = json.loads(QUESTIONS.read_text())
    cases = []
    with Browser(profile, headless=True) as chrome:
        for page in dict.fromkeys(q["page"] for q in questions):
            tab = chrome.open(page)
            if page == "rows":  # reveal all hover actions equally, without indicating a target
                chrome.evaluate("document.querySelectorAll('td.acts button').forEach(b => b.style.opacity = 1)")
            chrome.evaluate("document.fonts.ready.then(() => true)")
            png = folder / (page + ".png")
            data = chrome.call("Page.captureScreenshot", chrome.session, format="png")["data"]
            png.write_bytes(base64.b64decode(data))
            for q in (q for q in questions if q["page"] == page):
                controls = chrome.evaluate("((target) => " + CONTROLS + ")(" + json.dumps(q["target"]) + ")")
                if not 1 <= len(controls) <= len(IDS):
                    raise ValueError(f"{page}: {len(controls)} controls")
                hits = [letter for letter, c in zip(IDS, controls) if c.pop("hit")]
                if len(hits) != int(q["target"] is not None):
                    raise ValueError(f"{page}: target {q['target']} has {len(hits)} hits: {controls}")
                choices = [dict(id=letter, **c) for letter, c in zip(IDS, controls)]
                choices.append(dict(id="none", role="other", label="none of these"))
                cases.append(dict(page=page, png=png.name, lang=q["lang"], request=q["request"],
                                  choices=choices, answer=hits[0] if hits else "none"))
            chrome.call("Target.closeTarget", targetId=tab)
    (folder / "cases.json").write_text(json.dumps(cases, ensure_ascii=False, indent=2))
    return cases
