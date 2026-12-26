#!/usr/bin/env python3
"""A stand-in Eye driver for run.py's tests: speaks the driver protocol (run.py's docstring) and is always synthetic.

  fake_driver.py describe
  fake_driver.py run <task.json> <out.json>

What it does per task comes from the JSON file in EYE_FAKE_PLAN: {"model": label, "real": false, "log": file,
"tasks": {task id: {"status", "steps", "step_ms", "actions", "cause", "sleep_s", "exit", "no_result", "ops"}}}.
"ops" are file changes inside the task's bench folder, as a person in Finder would make them:
["mkdir", rel] · ["move", rel, rel] · ["delete", rel] · ["write", rel, text] · ["zip", rel.zip, rel, ...]. A task
not in the plan gives up after one step. Each run appends {"id", "attempt", "home", "goal", "audio", "keys"} to "log"
so a test sees what the driver was given. "real" is honoured only so a test can check report.py's counting; the
runner's results stay synthetic through the fake probe.
"""
import json
import os
import sys
import time
import zipfile
from pathlib import Path


def inside(root, rel):
    path = (Path(root) / rel).resolve()
    if Path(root).resolve() not in path.parents:
        raise SystemExit(f"{rel} leaves the bench folder")
    return path


def apply(root, ops):
    for op in ops:
        if op[0] == "mkdir":
            inside(root, op[1]).mkdir(parents=True, exist_ok=True)
        elif op[0] == "move":
            inside(root, op[1]).rename(inside(root, op[2]))
        elif op[0] == "delete":
            inside(root, op[1]).unlink()
        elif op[0] == "write":
            inside(root, op[1]).write_text(op[2], encoding="utf-8")
        elif op[0] == "zip":
            with zipfile.ZipFile(inside(root, op[1]), "w") as z:
                for rel in op[2:]:
                    z.write(inside(root, rel), rel)


def main(argv):
    plan = json.loads(Path(os.environ["EYE_FAKE_PLAN"]).read_text(encoding="utf-8")) if os.environ.get("EYE_FAKE_PLAN") else {}
    if argv[:1] == ["describe"]:
        print(json.dumps({"name": "fake_driver", "real": bool(plan.get("real")), "model": plan.get("model", "fake-model")}))
        return 0
    task = json.loads(Path(argv[1]).read_text(encoding="utf-8"))
    step = plan.get("tasks", {}).get(task["id"], {"status": "gave_up", "steps": 1, "step_ms": [5]})
    if plan.get("log"):
        with open(plan["log"], "a", encoding="utf-8") as f:
            f.write(json.dumps({"id": task["id"], "attempt": task["attempt"], "home": os.environ.get("AI_ILLUMINATI_TEST_HOME"),
                                "goal": task.get("goal"), "audio": task.get("audio"), "keys": sorted(task)}, ensure_ascii=False) + "\n")
    time.sleep(step.get("sleep_s", 0))
    if task.get("folder"):
        apply(task["folder"], step.get("ops", []))
    if step.get("exit"):
        return step["exit"]
    if not step.get("no_result"):
        out = {k: step[k] for k in ("status", "steps", "step_ms", "actions", "cause", "first_action_ms") if k in step}
        Path(argv[2]).write_text(json.dumps(out), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
