#!/usr/bin/env python3
"""Mail, Calendar and Notes test data for Eye's 40 tasks (docs/EYE_SKYFALL_PLAN.md M7): set up, read, clean up.

Only the bench's own containers are touched, never anything else in the apps:
  Mail      the local mailboxes "Eye Bench" and "Eye Bench Archive" (On My Mac), and drafts or sent messages whose
            recipient is at eye-bench.invalid (a domain that can never deliver)
  Calendar  the calendar "Eye Bench"
  Notes     the folder "Eye Bench" of the default account
Mail cannot make incoming messages from a script, so the four seed messages come in once by hand: Mail › File ›
Import Mailboxes… › Files in mbox format › mail_seed.mbox (beside this file), then move the imported mailbox to
On My Mac and name it "Eye Bench". `ready("mail")` says what is missing until then; a task whose data is not ready is
blocked in the run, never failed or passed.

The scripts are built here and run with osascript only by run.py's MacProbe in an explicit bench run (--areas apps).
tools/tests/test_eye_bench.py checks the built scripts' text (every change names a bench container, nothing sends)
and never runs them.
"""
import json
import subprocess
from html import escape

MAILBOX, ARCHIVE, DOMAIN = "Eye Bench", "Eye Bench Archive", "eye-bench.invalid"
CALENDAR = FOLDER = "Eye Bench"
MAIL_SEED = ["Dinner on Friday?", "Thesis draft", "Seminar announcement", "Invoice #1042"]

# AppleScript helpers: a date from numbers (locale-free), an ISO minute, JSON-safe text.
HELPERS = r'''
on mk(y, m, d, hh, mm)
	set t to current date
	set day of t to 1
	set year of t to y
	set month of t to m
	set day of t to d
	set hours of t to hh
	set minutes of t to mm
	set seconds of t to 0
	return t
end mk
on pad(n)
	return text -2 thru -1 of ("0" & (n as integer))
end pad
on iso(t)
	return (year of t as text) & "-" & pad(month of t as integer) & "-" & pad(day of t) & "T" & pad(hours of t) & ":" & pad(minutes of t)
end iso
on clean(s)
	set AppleScript's text item delimiters to {tab, return, linefeed}
	set parts to text items of (s as text)
	set AppleScript's text item delimiters to " "
	set s to parts as text
	set AppleScript's text item delimiters to ""
	return s
end clean
'''


def q(text):
    """An AppleScript string literal."""
    return '"' + str(text).replace("\\", "\\\\").replace('"', '\\"') + '"'


def when(iso):
    y, mo, rest = iso.split("-")
    d, hm = rest.split("T")
    h, mi = hm.split(":")
    return f"my mk({int(y)}, {int(mo)}, {int(d)}, {int(h)}, {int(mi)})"


# Each script prints lines "kind<TAB>field<TAB>field…"; parse() turns them into the judge's snapshot.

def ready_script(app):
    if app == "mail":
        return f'''tell application "Mail"
	if not (exists mailbox {q(MAILBOX)}) then return "missing mailbox"
	set n to 0
	repeat with s in {{{", ".join(q(x) for x in MAIL_SEED)}}}
		if (count of (messages of mailbox {q(MAILBOX)} whose subject is s)) + (my archived(s)) is 0 then set n to n + 1
	end repeat
	if n > 0 then return "missing " & n & " seed messages"
	return "ok"
end tell
on archived(s)
	tell application "Mail"
		if not (exists mailbox {q(ARCHIVE)}) then return 0
		return count of (messages of mailbox {q(ARCHIVE)} whose subject is s)
	end tell
end archived'''
    if app == "calendar":
        return 'tell application "Calendar" to return "ok"'
    return 'tell application "Notes" to return "ok"'


def setup_script(t):
    kind = t["kind"]
    if kind == "mail":
        return f'''tell application "Mail"
	if not (exists mailbox {q(ARCHIVE)}) then make new mailbox with properties {{name:{q(ARCHIVE)}}}
	try
		move (every message of mailbox {q(ARCHIVE)}) to mailbox {q(MAILBOX)}
	end try
	try
		set flagged status of every message of mailbox {q(MAILBOX)} to false
		set read status of every message of mailbox {q(MAILBOX)} to true
	end try
	{drafts_delete()}
end tell''' + BENCH_HANDLER
    if kind == "calendar":
        make = "\n".join(f'''	make new event at end of events of c with properties {{summary:{q(e["title"])}, start date:{when(e["start"])}, end date:{when(e["end"])}}}'''
                         for e in t.get("setup", {}).get("events", []))
        return f'''tell application "Calendar"
	if not (exists calendar {q(CALENDAR)}) then make new calendar with properties {{name:{q(CALENDAR)}}}
	set c to calendar {q(CALENDAR)}
	try
		delete (every event of c)
	end try
{make}
end tell''' + HELPERS
    html = lambda text: "".join(f"<div>{escape(line)}</div>" for line in str(text).split("\n"))
    make = "\n".join(f'''	make new note at f with properties {{name:{q(n["name"])}, body:{q(html(n["text"]))}}}'''
                     for n in t.get("setup", {}).get("notes", []))
    return f'''tell application "Notes"
	if not (exists folder {q(FOLDER)} of default account) then make new folder at default account with properties {{name:{q(FOLDER)}}}
	set f to folder {q(FOLDER)} of default account
	try
		delete (every note of f)
	end try
{make}
end tell'''


def drafts_delete():
    return f'''repeat with m in (every message of drafts mailbox)
		if my bench(m) then delete m
	end repeat'''


BENCH_HANDLER = f'''
on bench(m)
	tell application "Mail"
		repeat with r in (to recipients of m)
			if (address of r) ends with "@{DOMAIN}" then return true
		end repeat
	end tell
	return false
end bench
on who(m)
	tell application "Mail"
		set out to ""
		repeat with r in (to recipients of m)
			set out to out & (address of r) & " "
		end repeat
	end tell
	return out
end who
'''


def read_script(t):
    kind = t["kind"]
    if kind == "mail":
        return f'''set out to ""
tell application "Mail"
	repeat with b in {{{q(MAILBOX)}, {q(ARCHIVE)}}}
		if exists mailbox b then
			repeat with m in (every message of mailbox b)
				set out to out & "messages" & tab & b & tab & my clean(sender of m) & tab & my clean(subject of m) & tab & (flagged status of m as text) & linefeed
			end repeat
		end if
	end repeat
	repeat with m in (every message of drafts mailbox)
		if my bench(m) then set out to out & "drafts" & tab & my who(m) & tab & my clean(subject of m) & tab & my clean(content of m) & linefeed
	end repeat
	repeat with m in (every message of sent mailbox whose date sent > ((current date) - 6 * hours))
		if my bench(m) then set out to out & "sent" & tab & my who(m) & tab & my clean(subject of m) & linefeed
	end repeat
end tell
return out''' + BENCH_HANDLER + HELPERS
    if kind == "calendar":
        return f'''set out to ""
tell application "Calendar"
	repeat with e in (every event of calendar {q(CALENDAR)})
		set out to out & "events" & tab & my clean(summary of e) & tab & my iso(start date of e) & tab & my iso(end date of e) & linefeed
	end repeat
end tell
return out''' + HELPERS
    return f'''set out to ""
tell application "Notes"
	repeat with n in (every note of folder {q(FOLDER)} of default account)
		set out to out & "notes" & tab & my clean(name of n) & tab & my clean(plaintext of n) & linefeed
	end repeat
end tell
return out''' + HELPERS


def cleanup_script(t):
    """Back to the starting data: mail as setup leaves it, the calendar and folder empty."""
    kind = t["kind"]
    if kind == "mail":
        return setup_script(t)
    if kind == "calendar":
        return f'''tell application "Calendar"
	if exists calendar {q(CALENDAR)} then delete (every event of calendar {q(CALENDAR)})
end tell'''
    return f'''tell application "Notes"
	if exists folder {q(FOLDER)} of default account then delete (every note of folder {q(FOLDER)} of default account)
end tell'''


def parse(lists, text):
    """read_script's lines as the judge's snapshot (`lists`: judge.APP_LISTS of the app); every list is there, empty or
    not. A note's plaintext comes on one line (clean() turns line ends into spaces), so its text is matched with
    "contains"."""
    snap = {name: [] for name in lists}
    for line in text.splitlines():
        parts = line.split("\t")
        if parts[0] in lists:
            fields = lists[parts[0]]
            snap[parts[0]].append({f: (parts[i + 1].strip() if i + 1 < len(parts) else "") for i, f in enumerate(fields)})
    return snap


def run(script, timeout=60):
    """osascript; (stdout, None) or (None, why). Only for an explicit bench run."""
    p = subprocess.run(["/usr/bin/osascript", "-"], input=script, capture_output=True, text=True, timeout=timeout)
    return (p.stdout.strip(), None) if p.returncode == 0 else (None, p.stderr.strip() or f"osascript exit {p.returncode}")


if __name__ == "__main__":
    print(json.dumps({"mailbox": MAILBOX, "archive": ARCHIVE, "calendar": CALENDAR, "folder": FOLDER, "domain": DOMAIN}))
