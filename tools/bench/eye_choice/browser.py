"""A private Chrome process and DevTools pipe. No open port or access to existing tabs."""
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import time

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
PAGES = Path(__file__).resolve().parents[1] / "eye_pages"


class Browser:
    def __init__(self, profile, headless=False):
        self.profile, self.headless = profile, headless
        self.serial, self.buffer = 0, b""

    def __enter__(self):
        # Chrome reads CDP on fd 3 and writes to fd 4. Map Popen's pipes in the child.
        launch = ("import os,sys; os.dup2(0,3); os.dup2(1,4); os.dup2(2,1); "
                  "os.dup2(os.open(os.devnull,os.O_RDONLY),0); os.execv(sys.argv[1],sys.argv[1:])")
        flags = ["--no-first-run", "--no-default-browser-check", "--disable-background-networking",
                 "--disable-sync", "--disable-extensions", "--remote-debugging-pipe",
                 # On the main display, the one Eye watches by default; else Chrome may open on another monitor.
                 "--window-position=0,40", "--window-size=1280,900", "--force-device-scale-factor=1", "--use-mock-keychain",
                 "--user-data-dir=" + str(self.profile)]
        if self.headless:
            flags += ["--headless=new", "--disable-gpu"]
        self.profile.mkdir(parents=True, exist_ok=True)
        env = dict(os.environ, HOME=str(self.profile), TMPDIR=str(self.profile), AI_ILLUMINATI_TEST_HOME=str(self.profile))
        self.proc = subprocess.Popen([sys.executable, "-B", "-c", launch, os.environ.get("CHROME", CHROME),
                                      *flags, "about:blank"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env,
                                     stderr=None if os.environ.get("EYE_CHROME_LOG") else subprocess.DEVNULL)
        return self

    def __exit__(self, *_):
        try:   # asks Chrome to quit now rather than when it notices the closed pipe
            self.proc.stdin.write(json.dumps(dict(id=self.serial + 1, method="Browser.close")).encode() + b"\0")
            self.proc.stdin.flush()
        except OSError:
            pass
        try:   # a Chrome that already quit: the unsent bytes fail again here, and must not replace the run's own error
            self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()
        self.proc.stdout.close()

    def call(self, method, session=None, **params):
        self.serial += 1
        msg = dict(id=self.serial, method=method, params=params)
        if session:
            msg["sessionId"] = session
        self.proc.stdin.write(json.dumps(msg).encode() + b"\0")
        self.proc.stdin.flush()
        deadline = time.monotonic() + 20
        while True:
            while b"\0" not in self.buffer:
                if not select.select([self.proc.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                    raise TimeoutError("Chrome " + method)
                data = os.read(self.proc.stdout.fileno(), 65536)
                if not data:
                    raise RuntimeError(f"Chrome closed the DevTools pipe during {method} (exit {self.proc.poll()})")
                self.buffer += data
            line, self.buffer = self.buffer.split(b"\0", 1)
            reply = json.loads(line)
            if reply.get("id") == self.serial:
                if "error" in reply:
                    raise RuntimeError(str(reply["error"]))
                return reply["result"]

    def evaluate(self, expression):
        result = self.call("Runtime.evaluate", self.session, expression=expression, returnByValue=True, awaitPromise=True)
        if "exceptionDetails" in result:
            raise RuntimeError(str(result["exceptionDetails"]))
        return result["result"].get("value")

    def open(self, page, query="reset=1"):
        url = (PAGES / (page + ".html")).as_uri() + "?" + query
        target = self.call("Target.createTarget", url="about:blank")["targetId"]
        self.session = self.call("Target.attachToTarget", targetId=target, flatten=True)["sessionId"]
        if self.headless:
            self.call("Emulation.setDeviceMetricsOverride", self.session, width=1280, height=900,
                      deviceScaleFactor=1, mobile=False)
        # Practice pages already record copy actions. Keep the machine's clipboard private.
        self.call("Page.addScriptToEvaluateOnNewDocument", self.session,
                  source="Object.defineProperty(navigator,'clipboard',{value:{writeText:async()=>{}}});"
                         "document.addEventListener('copy',e=>e.preventDefault(),true)")
        self.call("Page.navigate", self.session, url=url)
        deadline = time.monotonic() + 10
        while not self.evaluate("document.readyState === 'complete' && !!window.bench"):
            if time.monotonic() > deadline:
                raise TimeoutError("Loading " + page)
            time.sleep(.05)
        self.call("Page.bringToFront", self.session)
        if page == "popup":
            time.sleep(.5)
        return target
