#!/usr/bin/env python3
"""tools/paper/paper_check.py on a throwaway paper folder (no network: the lookups get a fake fetch)."""
import contextlib, io, json, os, shutil, sys, tempfile, unittest, urllib.error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "paper"))
import paper_check as pc  # noqa: E402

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


if __name__ == "__main__":
    unittest.main(verbosity=1)
