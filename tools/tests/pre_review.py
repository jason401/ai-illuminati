"""Fast feedback before request_review. Never a substitute for the final test."""
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
UI = {"app/modules/AIChat/" + name + ".swift"
      for name in ("ChatWindow", "ChatSidebar", "ChatSidebarRows")}


def changed(root):
    # NUL-delimited, with both ends of renames. Include staged and untracked files.
    def paths(*args):
        raw = subprocess.check_output(["git", *args], cwd=root)
        return {os.fsdecode(p) for p in raw.split(b"\0") if p}
    return (paths("diff", "--name-only", "--no-renames", "-z", "HEAD", "--")
            | paths("ls-files", "--others", "--exclude-standard", "-z"))


def scope(paths):
    if paths == {"README.md"}:
        return "readme"
    if paths & UI and paths <= UI | {"README.md"}:
        return "screens"
    return "general"


def screens(work):
    # Same offscreen checks as run_mode2 stage 11. Build fresh from this tree.
    modules, home = work / "modules", work / "home"
    home.mkdir()
    # Allow Swift to reuse its SDK cache. Project modules and the test home stay private to this run.
    opts = ["-j4"]
    subprocess.run(["zsh", "tools/build_modules.sh", modules, "-enable-testing", *opts], check=True)
    sources = sorted(p for p in Path("app/macos").glob("*.swift") if p.name != "main.swift")
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", *opts, "-I", modules,
                    "-o", work / "screens", *sorted(modules.glob("lib*.a")), *sources,
                    "tools/tests/screens_idle.swift"], check=True)
    subprocess.run([work / "screens"], env=dict(os.environ, AI_ILLUMINATI_TEST_HOME=str(home)),
                   timeout=60, check=True)


def main():
    os.chdir(ROOT)
    paths = changed(ROOT)
    kind = scope(paths)
    print(f"[1/2] Pre-review checks ({kind}). Full test still required after review.", flush=True)
    subprocess.run(["git", "diff", "--check", "HEAD", "--"], check=True)
    subprocess.run(["zsh", "tools/check_modules.sh", "fast"], check=True)
    subprocess.run(["python3", "-B", "tools/tests/data_folder_rule.py"], check=True)
    if kind == "screens":
        print("[2/2] Build modules and check chat screens", flush=True)
        with tempfile.TemporaryDirectory(prefix="ai-review-", dir="/tmp") as tmp:
            screens(Path(tmp))
    else:
        print("[2/2] Check changed Swift syntax where applicable", flush=True)
        for path in sorted(paths):
            file = ROOT / path
            if path.endswith(".swift") and file.is_file() and not file.is_symlink():
                subprocess.run(["xcrun", "swiftc", "-frontend", "-parse", file], check=True)
    print("Pre-review checks only. Request review now, then run test on the final changes.")


if __name__ == "__main__":
    main()
