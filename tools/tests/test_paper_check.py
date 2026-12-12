#!/usr/bin/env python3
"""tools/paper/paper_check.py, cite_evidence.py and data_manifest.py on a throwaway paper folder (no network: the lookups get a fake fetch)."""
import contextlib, io, json, os, shutil, sys, tempfile, unittest, urllib.error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "paper"))
import paper_check as pc  # noqa: E402
import cite_evidence as ce  # noqa: E402
import data_manifest as dm  # noqa: E402

TEMPLATE = os.path.join(HERE, "..", "paper", "template")


class PaperCheckTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="paper-check-")
        shutil.copytree(TEMPLATE, self.root, dirs_exist_ok=True)
        self.write("results/small.json", json.dumps({"tiny": 0.1}))
        self.write("results/theory.json", json.dumps({
            "T250": {"d3db_mm": 0.7412, "lam_mm": {"value": 2.07, "unit": "mm"}, "_note": "free text"},
            "K650": {"theta_deg": {"value": 43.3, "tol": 0.2}}}))
        self.write("manuscript/refs.bib", "@article{lamb1917,\n  title = {On waves in an elastic plate},\n  doi = {10.1098/rspa.1917.0008},\n  year = {1917}\n}\n"
                                          "@book{auld1973,\n  title = {Acoustic Fields and Waves in Solids},\n  year = {1973}\n}\n")
        self.write("sources/citations.tsv", "key\tpage\tquote\tclaim\nlamb1917\tp. 114\t\"waves in an elastic plate\"\tRayleigh-Lamb modes\n")

    def tearDown(self):
        shutil.rmtree(self.root)

    def write(self, rel, text):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)

    def levels(self, report, level):
        return [i["msg"] for i in report.items if i["level"] == level]

    def test_clean_manuscript_passes(self):
        self.write("manuscript/main.md", "The focus is [[0.74 mm|theory.T250.d3db_mm]] wide at [[43.4°|theory.K650.theta_deg]] [@lamb1917] (Fig. 1).\n\n"
                                         "*Fig. 1. Concept.*\n")
        report = pc.check(self.root)
        self.assertEqual(self.levels(report, "ERROR"), [])
        self.assertEqual(self.levels(report, "WARN"), [])

    def test_catches_planted_mistakes(self):
        self.write("manuscript/main.md",
                   "Width [[0.80 mm|theory.T250.d3db_mm]], wavelength [[2.07 µm|theory.T250.lam_mm]], [[3|theory.nope]].\n"
                   "An old slide value of 38 kPa slipped in [@missing2020] and [@auld1973], see Fig. 2.\n"
                   "This is due to the bond [해석]. Width is [x] mm. Depth [TBD: K 200 kHz hydrophone].\n")
        report = pc.check(self.root)
        errors = "\n".join(self.levels(report, "ERROR"))
        warns = "\n".join(self.levels(report, "WARN"))
        self.assertIn("text says 0.80, results say 0.7412", errors)       # wrong number
        self.assertIn("unit 'µm' but results unit is 'mm'", errors)       # wrong unit
        self.assertIn("theory.nope", errors)                              # unknown id
        self.assertIn("@missing2020: not in manuscript/refs.bib", errors)  # invented citation
        self.assertIn("Fig. 2 is referenced but has no caption", errors)  # missing figure
        self.assertIn("'38 kPa'", warns)                                  # untraced number
        self.assertIn("@auld1973: no supporting quote", warns)            # citation without evidence
        self.assertIn("not yet approved", warns)
        self.assertIn("open placeholder [x]", warns)
        self.assertIn("open placeholder [TBD: K 200 kHz hydrophone]", warns)
        strict = pc.check(self.root, strict=True)
        self.assertIn("'38 kPa'", "\n".join(self.levels(strict, "ERROR")))
        self.write("manuscript/main.md", "Depth [TBD: K 200 kHz hydrophone]. Prior work [ref?: plate focusing].\n")
        strict_marks = "\n".join(self.levels(pc.check(self.root, strict=True), "ERROR"))
        self.assertIn("open placeholder [TBD: K 200 kHz hydrophone]", strict_marks)  # annotated marks block a strict build
        self.assertIn("open placeholder [ref?: plate focusing]", strict_marks)
        self.write("manuscript/main.md", "Tiny [[1e-3|small.tiny]] and [[1.0e-1|small.tiny]].\n")
        sci = "\n".join(self.levels(pc.check(self.root), "ERROR"))
        self.assertIn("text says 1e-3", sci)                              # exponent counts in the rounding
        self.assertNotIn("1.0e-1", sci)

    def test_ignores_code_math_comments_and_marked_lines(self):
        self.write("manuscript/main.md", "<!-- 12 mm in a comment -->\n`5 mm` and $d = 3 mm$\n```\n7 mm\n```\n"
                                         "Design value 1.1 mm. <!-- untraced-ok -->\nMail me@example.com about @fig:one. The −3 dB width and -6 dB contour.\n")
        report = pc.check(self.root)
        self.assertEqual(self.levels(report, "ERROR"), [])
        self.assertEqual([m for m in self.levels(report, "WARN") if "number" in m], [])

    def test_figure_order_caption_and_provenance(self):
        self.write("manuscript/main.md", "See Fig. 2 and Figs. 1 and 3(b).\n\n*Fig. 1. a*\n\n*Fig. 2. b*\n\n*Fig. 3. c*\n\n*Fig. 4. unused*\n")
        self.write("figures/fig1.py", "print(1)\n")
        prov = {"script": "figures/fig1.py", "script_sha256": pc.sha256(os.path.join(self.root, "figures/fig1.py")),
                "inputs": {"results/theory.json": "0" * 64}}
        self.write("figures/out/fig1.json", json.dumps(prov))
        warns = "\n".join(self.levels(pc.check(self.root), "WARN"))
        self.assertIn("first mentioned in the order [2, 1, 3]", warns)
        self.assertIn("Fig. 4 has a caption but the text never refers to it", warns)
        self.assertIn("results/theory.json changed after the figure was drawn", warns)
        self.assertNotIn("figures/fig1.py changed", warns)

    def test_manifest_size_and_hash(self):
        raw = os.path.join(self.root, "data", "raw.bin")
        with open(raw, "wb") as f:
            f.write(b"abc")
        self.write("data/MANIFEST.tsv", f"path\tbytes\tsha256\tnote\ndata/raw.bin\t3\t{pc.sha256(raw)}\tscan\n/nowhere/x.mat\t1\t\tgone\n")
        report = pc.check(self.root, rehash=True)
        self.assertEqual(self.levels(report, "ERROR"), [])
        self.assertIn("raw data not on this Mac", "\n".join(self.levels(report, "WARN")))
        with open(raw, "wb") as f:
            f.write(b"abd")
        self.assertIn("sha256 differs", "\n".join(self.levels(pc.check(self.root, rehash=True), "ERROR")))

    def test_online_lookup_uses_fetch_and_never_calls_missing_fake(self):
        self.write("manuscript/main.md", "Plates [@lamb1917; @auld1973].\n")
        calls = []

        def fetch(url):
            calls.append(url)
            if "crossref" in url:
                return {"message": {"title": ["On waves in an elastic plate"]}}
            return {"results": []}

        report = pc.check(self.root, online=True, fetch=fetch)
        self.assertEqual(len(calls), 2)
        self.assertIn("DOI found on Crossref", "\n".join(self.levels(report, "INFO")))
        self.assertIn("auld1973: unverified", "\n".join(i["where"] + ": " + i["msg"] for i in report.items))

        def gone(url):
            raise urllib.error.HTTPError(url, 404, "nf", {}, None)

        self.assertIn("not found on Crossref", "\n".join(self.levels(pc.check(self.root, online=True, fetch=gone), "ERROR")))

    def test_export_strips_marks(self):
        self.write("manuscript/main.md", "Width [[0.74 mm|theory.T250.d3db_mm]] because of the bond. [해석✓]\n")
        out = os.path.join(self.root, "build", "main.md")
        quiet = lambda: contextlib.redirect_stdout(io.StringIO())
        with quiet():
            self.assertEqual(pc.main([self.root, "--export", out]), 0)
        self.assertEqual(pc.read(out), "Width 0.74 mm because of the bond.\n")
        self.write("manuscript/main.md", "Width [[0.9 mm|theory.T250.d3db_mm]].\n")
        with quiet(), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(pc.main([self.root, "--export", out]), 1)

    def test_confined_reads_nothing_outside(self):
        secret = tempfile.mkdtemp(prefix="paper-outside-")
        try:
            with open(os.path.join(secret, "notes.md"), "w") as f:
                f.write("Secret 42 mm [[9 mm|nope.x]]\n")
            with open(os.path.join(secret, "x.json"), "w") as f:
                f.write(json.dumps({"x": 1}))
            os.symlink(os.path.join(secret, "notes.md"), os.path.join(self.root, "manuscript", "leak.md"))
            os.symlink(os.path.join(secret, "x.json"), os.path.join(self.root, "results", "leak.json"))
            self.write("figures/out/f.json", json.dumps({"inputs": {os.path.join(secret, "x.json"): "0" * 64}}))
            self.write("data/MANIFEST.tsv", "path\tbytes\tsha256\tnote\n" + os.path.join(secret, "x.json") + "\t1\tabc\tprobe\n")
            self.write("manuscript/main.md", "Plain text.\n")
            with contextlib.redirect_stdout(io.StringIO()) as out:
                pc.main([self.root, "--confined"])
            text = out.getvalue()
            self.assertNotIn("42", text)
            self.assertNotIn("nope.x", text)
            self.assertNotIn("changed size", text)
            self.assertIn("links outside the paper folder", text)
            self.assertIn("outside the paper folder: not checked here", text)
            pc.CONFINE = None
            self.assertIn("changed size", "\n".join(i["msg"] for i in pc.check(self.root).items), "without --confined the folder's own run checks it")
        finally:
            pc.CONFINE = None
            shutil.rmtree(secret)


class CiteEvidenceTests(unittest.TestCase):
    """Which cited papers lack a quote, and which have a free PDF (OpenAlex answers are fakes)."""
    setUp, tearDown, write = PaperCheckTests.setUp, PaperCheckTests.tearDown, PaperCheckTests.write
    def test_worklist(self):
        self.write("manuscript/refs.bib", "@article{lamb1917,\n  title = {On waves},\n  doi = {10.1098/rspa.1917.0008},\n}\n"
                                          "@article{kang2020,\n  title = {Wedge},\n  doi = {10.1/KANG},\n}\n"
                                          "@article{closed2019,\n  title = {Closed},\n  doi = {10.1/closed},\n}\n"
                                          "@book{auld1973,\n  title = {Acoustic Fields},\n}\n@article{unused,\n  doi = {10.1/unused},\n}\n")
        self.write("manuscript/main.md", "A [@lamb1917; @kang2020] B [@closed2019] C [@auld1973] D [@missing] (see @fig:one).\n")
        asked = []

        def fetch(url):
            asked.append(url)
            if url.endswith("10.1/kang"):
                return {"title": "Wedge", "best_oa_location": {"pdf_url": "https://example.org/kang.pdf"}}
            if url.endswith("10.1/closed"):
                return {"title": "Closed", "best_oa_location": None, "open_access": {"is_oa": False}}
            raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
        rows = {r[0]: r for r in ce.worklist(self.root, fetch=fetch)}
        self.assertEqual(rows["lamb1917"][2], "quoted")
        self.assertEqual(rows["kang2020"][2:4], ("oa_pdf", "https://example.org/kang.pdf"))
        self.assertEqual(rows["closed2019"][2], "no_oa")
        self.assertEqual(rows["auld1973"][2], "no_doi")
        self.assertEqual(rows["missing"][2], "no_doi")
        self.assertNotIn("unused", rows)
        self.assertNotIn("fig:one", rows)
        self.assertEqual(len(asked), 2, "quoted and DOI-less papers are not looked up")
        path = ce.write(self.root, list(rows.values()))
        lines = pc.read(path).splitlines()
        self.assertEqual(lines[1], "key\tdoi\tstatus\tpdf_url\ttitle")
        self.assertEqual(len(lines), 2 + len(rows))
        offline = {r[0]: r[2] for r in ce.worklist(self.root, online=False, fetch=fetch)}
        self.assertEqual(offline["kang2020"], "no_oa")
        self.assertEqual(len(asked), 2, "--offline asks nothing")


class DataManifestTests(unittest.TestCase):
    """Raw data files are listed with size, sha256 and what is inside; records are never rewritten."""
    def setUp(self):
        os.environ["DATA_MANIFEST_NO_VENV"] = "1"
        self.root = tempfile.mkdtemp(prefix="paper-manifest-")
        self.raw = tempfile.mkdtemp(prefix="paper-raw-")
        shutil.copytree(TEMPLATE, self.root, dirs_exist_ok=True)
        os.makedirs(os.path.join(self.raw, "run1", ".hidden"))
        with open(os.path.join(self.raw, "run1", "sweep.csv"), "w") as f:
            f.write("f_kHz,Vpp\n200,1.0\n250,1.5\n")
        with open(os.path.join(self.raw, "run1", "photo.jpg"), "wb") as f:
            f.write(b"x")
        with open(os.path.join(self.raw, "run1", ".hidden", "skip.csv"), "w") as f:
            f.write("a\n1\n")

    def tearDown(self):
        shutil.rmtree(self.root)
        shutil.rmtree(self.raw)

    def run_main(self, *args):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            code = dm.main(["--root", self.root, *args])
        return code, out.getvalue()

    def rows(self):
        text = pc.read(os.path.join(self.root, "data", "MANIFEST.tsv"))
        return [l.split("\t") for l in text.splitlines() if l and not l.startswith("#") and not l.startswith("path\t")]

    def test_scan_and_records(self):
        code, out = self.run_main(self.raw, "--dry")
        self.assertEqual(code, 0)
        self.assertEqual(self.rows(), [], "a dry run writes nothing")
        code, out = self.run_main(self.raw)
        rows = self.rows()
        csv_path = os.path.join(self.raw, "run1", "sweep.csv")
        self.assertEqual([r[0] for r in rows], [csv_path], "data files only; hidden folders and photos skipped")
        self.assertEqual(rows[0][1], str(os.path.getsize(csv_path)))
        self.assertEqual(rows[0][2], pc.sha256(csv_path))
        self.assertEqual(rows[0][3], "2 rows × 2 cols: f_kHz, Vpp")
        self.assertEqual(pc.check(self.root).errors, [], "paper_check accepts the rows")
        with open(csv_path, "a") as f:
            f.write("300,2.0\n")
        code, out = self.run_main(self.raw)
        self.assertEqual(self.rows(), rows, "a known file is not listed again")
        code, out = self.run_main(self.raw, "--rehash")
        self.assertEqual(code, 1)
        self.assertIn("CHANGED", out)
        self.assertEqual(self.rows(), rows, "a changed raw file is reported, its record is kept")

    def test_sources_file_and_inside_paths(self):
        code, out = self.run_main()
        self.assertEqual(code, 2, "no folders given or listed")
        inside = os.path.join(self.root, "data", "raw")
        os.makedirs(inside)
        with open(os.path.join(inside, "scope.tsv"), "w") as f:
            f.write("t\tv\n0\t1\n")
        with open(os.path.join(self.root, "data", "SOURCES.txt"), "a") as f:
            f.write(inside + "\n")
        code, out = self.run_main()
        self.assertEqual([r[0] for r in self.rows()], ["data/raw/scope.tsv"], "files inside the paper are listed relative to it")

    @unittest.skipUnless(dm.have("h5py"), "h5py not installed")
    def test_mat73_variables(self):
        import h5py
        import numpy as np
        path = os.path.join(self.raw, "run1", "field.mat")
        with h5py.File(path, "w", userblock_size=512) as f:
            f.create_dataset("p_xy", data=np.zeros((3, 4)))
        with open(path, "r+b") as f:
            f.write(b"MATLAB 7.3 MAT-file".ljust(116, b" "))
        self.assertEqual(dm.summary(path), "mat v7.3: p_xy[3x4] float64")


if __name__ == "__main__":
    unittest.main(verbosity=1)
