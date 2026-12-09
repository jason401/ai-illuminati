"""Shared figure style for IEEE journals and provenance for paper_check (results only, no raw data here)."""
import hashlib, json, os, subprocess, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

SINGLE, DOUBLE = 3.5, 7.16          # in, IEEE column widths
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "figures", "out")
plt.rcParams.update({
    "font.family": "DejaVu Sans", "font.size": 8, "axes.labelsize": 8, "axes.titlesize": 8,
    "xtick.labelsize": 7, "ytick.labelsize": 7, "legend.fontsize": 7, "legend.frameon": False,
    "axes.linewidth": 0.6, "lines.linewidth": 1.1, "xtick.major.width": 0.6, "ytick.major.width": 0.6,
    "xtick.major.size": 2.5, "ytick.major.size": 2.5, "savefig.dpi": 600, "figure.dpi": 150,
    "pdf.fonttype": 42, "ps.fonttype": 42,
})

def results(name):
    with open(os.path.join(ROOT, "results", name + ".json"), encoding="utf-8") as f:
        return json.load(f)

def _sha(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()

def save(fig, name, inputs):
    """Write figures/out/<name>.pdf/.png and <name>.json (script and input hashes, commit) for paper_check."""
    os.makedirs(OUT, exist_ok=True)
    fig.savefig(os.path.join(OUT, name + ".pdf"))
    fig.savefig(os.path.join(OUT, name + ".png"))
    script = os.path.relpath(os.path.abspath(sys.argv[0]), ROOT)
    try:
        commit = subprocess.run(["git", "-C", ROOT, "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
    except OSError:
        commit = ""
    prov = {"script": script, "script_sha256": _sha(os.path.join(ROOT, script)),
            "inputs": {p: _sha(os.path.join(ROOT, p)) for p in inputs}, "commit": commit}
    with open(os.path.join(OUT, name + ".json"), "w", encoding="utf-8") as f:
        json.dump(prov, f, indent=1)
    plt.close(fig)
