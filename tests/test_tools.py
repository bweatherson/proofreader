"""Tests for tools/: page cutting, the exporter and the apply step.

    python3 -I -m unittest discover -s tests       # from the repository root

Standard library only. The fixture book (tests/fixture/book) covers the cases
the page-cutting rules care about: front matter, a chapter heading, roman and
arabic page labels, a marker in mid-word position, a marker after a list prefix,
page breaks inside pipe tables (both directions), footnotes referenced twice,
an unreferenced footnote, and an unlabelled Gutenberg-style note.

tests/fixture/expected-pages.json holds the fingerprints. Book.swift must give
the same ones: that is the contract in docs/formats.md.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOLS = os.path.join(ROOT, "tools")
FIX = os.path.join(ROOT, "tests", "fixture")
CONFIG = os.path.join(FIX, "configs", "test-book.json")
sys.path.insert(0, TOOLS)
import pages as P  # noqa: E402


def book(root=os.path.join(FIX, "book")):
    return P.Book(root, P.quarto_chapters(root, pattern=r"text/\S+\.qmd"))


def run(*args, ok=True):
    r = subprocess.run([sys.executable, "-I", *args], capture_output=True, text=True)
    if ok and r.returncode != 0:
        raise AssertionError(f"{args} failed:\n{r.stdout}\n{r.stderr}")
    return r.stdout + r.stderr


class Pages(unittest.TestCase):
    def test_fingerprints(self):
        with open(os.path.join(FIX, "expected-pages.json"), encoding="utf-8") as f:
            want = json.load(f)
        b = book()
        got = {p.key: {"label": p.label, "file": p.file, "hash": p.hash,
                       "notes": [P.DEF.match(b.texts[p.file], a).group(1) for a, _ in p.notes]}
               for p in b.pages}
        self.assertEqual(got, want)

    def test_cutting_rules(self):
        b = book()
        src = {p.key: p.source(b.texts[p.file]) for p in b.pages}
        self.assertTrue(src["tbpvii"].lstrip().startswith("# The First Chapter"))   # heading on first page
        self.assertTrue(src["tbp1"].endswith("cut by the page"))                    # mid-line marker
        self.assertTrue(src["tbp3"].startswith("- [3]"))                            # list prefix
        self.assertIn("1915 | 102 |", src["tbp3"])                               # table stays with p. 3
        self.assertIn("| 7 | 8 |", src["tbp6"])                                    # table goes to p. 6
        self.assertNotIn("| 1 | 2 |", src["tbp5"])
        self.assertIn("unreferenced", " ".join(b.warnings).replace("has no reference", "unreferenced"))

    def test_fingerprint_rule(self):
        import hashlib
        self.assertEqual(P.fingerprint("x", ""), hashlib.sha1(b"x\n\x00\n").hexdigest()[:12])


class Exporter(unittest.TestCase):
    def test_export(self):
        with tempfile.TemporaryDirectory() as d:
            dest = os.path.join(d, "proj")
            out = run(os.path.join(TOOLS, "proofproject.py"), CONFIG, dest)
            self.assertIn("8 pages", out)
            with open(os.path.join(dest, "A Test Book.proofproject"), encoding="utf-8") as f:
                pj = json.load(f)
            self.assertEqual(pj["format"], "proofreader-project")
            self.assertEqual(pj["text"], ["text/ch01.qmd", "text/ch02.qmd"])
            self.assertEqual(pj["pages"], {"tbpvii": {"volume": "v1", "pdfPage": 7}})
            self.assertEqual(pj["volumes"][0]["pdfOffset"], 10)
            self.assertTrue(os.path.exists(os.path.join(dest, "text", "ch02.qmd")))
            again = run(os.path.join(TOOLS, "proofproject.py"), CONFIG, dest)
            self.assertIn("0 of 2 files updated", again)

    def test_refuses_dest_inside_text(self):
        out = run(os.path.join(TOOLS, "proofproject.py"), CONFIG,
                  os.path.join(FIX, "book", "text"), ok=False)
        self.assertIn("outside the book", out)


class Apply(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.book = os.path.join(self.tmp, "book")
        shutil.copytree(os.path.join(FIX, "book"), self.book)
        self.proj = os.path.join(self.tmp, "proj")
        os.makedirs(os.path.join(self.proj, "reviews"))
        self.b = book(self.book)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def page(self, key):
        p = self.b.by_key[key]
        t = self.b.texts[p.file]
        return p, p.source(t), p.notes_text(t)

    def sug(self, id, key, comment, **kw):
        p, src, notes = self.page(key)
        s = {"id": id, "key": key, "label": p.label, "file": p.file, "status": "open",
             "at": "2026-11-29T10:00:00-05:00", "comment": comment, "hash": p.hash}
        if "proposed" in kw:
            s["original"], s["proposed"] = src, kw["proposed"](src)
        if "proposed_notes" in kw:
            s["original_notes"], s["proposed_notes"] = notes, kw["proposed_notes"](notes)
        return s

    def reviews(self, name, sugs, marks=None):
        with open(os.path.join(self.proj, "reviews", name + ".json"), "w", encoding="utf-8") as f:
            json.dump({"format": "proofreader-review", "version": 1, "reviewer": name,
                       "pages": marks or {}, "suggestions": sugs}, f)

    def ar(self, *args, ok=True):
        return run(os.path.join(TOOLS, "apply_reviews.py"), CONFIG, self.proj,
                   "--book", self.book, "--by", "tester", *args, ok=ok)

    def text(self, rel="text/ch01.qmd"):
        with open(os.path.join(self.book, rel), encoding="utf-8") as f:
            return f.read()

    def test_round(self):
        self.reviews("Ed One", [
            self.sug("aaaa0001", "tbp7", "typo", proposed=lambda s: s.replace("seven", "Seven")),
            self.sug("aaaa0002", "tbp2", "note", proposed_notes=lambda n: n.replace("page two", "page 2")),
            self.sug("aaaa0003", "tbp6", "query"),
        ], marks={"tbp1": {"status": "correct", "hash": self.b.by_key["tbp1"].hash, "at": "x"}})
        self.reviews("Ed Two", [
            self.sug("bbbb0001", "tbp7", "other word", proposed=lambda s: s.replace("the last", "the end")),
            self.sug("bbbb0002", "tbp7", "same word", proposed=lambda s: s.replace("seven", "VII")),
            self.sug("bbbb0003", "tbp1", "drops a marker", proposed=lambda s: s.replace("[1]{#tbp1 .pagenum}", "")),
        ])
        before = self.text("text/ch02.qmd")
        out = self.ar("apply", "--clean")
        self.assertIn("dry run", out)
        self.assertEqual(self.text("text/ch02.qmd"), before)            # dry run writes nothing

        out = self.ar("apply", "aaaa0001", "aaaa0002", "bbbb0001", "bbbb0002", "bbbb0003", "--write")
        self.assertIn("applied aaaa0001 (clean)", out)
        self.assertIn("applied aaaa0002 (clean)", out)
        self.assertIn("applied bbbb0001 (moved)", out)                   # rebased onto aaaa0001
        self.assertIn("bbbb0002: stale", out)                            # conflicts with aaaa0001
        self.assertIn("bbbb0003: refused", out)                          # would remove tbp1
        t2 = self.text("text/ch02.qmd")
        self.assertIn("Page Seven, the end.", t2)
        self.assertIn("A note on page 2,\n    with a second line.", self.text())
        self.assertIn("[1]{#tbp1 .pagenum}", self.text())

        with open(os.path.join(self.book, "review", "applied.json"), encoding="utf-8") as f:
            led = json.load(f)["entries"]
        self.assertEqual({k: v["status"] for k, v in led.items()},
                         {"ed-one:aaaa0001": "applied", "ed-one:aaaa0002": "applied",
                          "ed-two:bbbb0001": "applied"})
        self.assertEqual(book(self.book).by_key["tbp7"].hash, led["ed-two:bbbb0001"]["hash_after"])

        self.ar("reject", "aaaa0003", "--reason", "as printed")
        self.ar("done", "bbbb0002", "--note", "by hand")
        listing = self.ar("list")
        self.assertIn("bbbb0003", listing)
        self.assertNotIn("aaaa0003", listing)

        prov = os.path.join(self.tmp, "prov.tsv")
        self.ar("provenance", "--out", prov)
        with open(prov, encoding="utf-8") as f:
            rows = {r.split("\t")[0]: r.split("\t")[3] for r in f.read().splitlines()[1:]}
        self.assertEqual(rows["tbp1"], "checked")
        self.assertEqual(rows["tbp7"], "unchecked")


PCONFIG = os.path.join(FIX, "configs", "test-pagebook.json")


class PageFiles(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.book = os.path.join(self.tmp, "pagebook")
        shutil.copytree(os.path.join(FIX, "pagebook"), self.book)
        self.proj = os.path.join(self.tmp, "proj")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_pages_and_export(self):
        files = ["pages/p0vii.txt", "pages/p001.txt", "pages/p002.txt"]
        b = P.Book(self.book, files, "page-files")
        self.assertEqual([(p.key, p.label) for p in b.pages], [("p0vii", "vii"), ("p001", "1"), ("p002", "2")])
        p = b.by_key["p001"]
        self.assertEqual(p.hash, P.fingerprint(b.texts[p.file], ""))
        with open(os.path.join(FIX, "expected-pagefiles.json"), encoding="utf-8") as f:
            want = json.load(f)
        self.assertEqual({p.key: {"label": p.label, "file": p.file, "hash": p.hash, "notes": []}
                          for p in b.pages}, want)
        out = run(os.path.join(TOOLS, "proofproject.py"), PCONFIG, self.proj, "--book", self.book)
        self.assertIn("rendered: 3 of 3", out)
        with open(os.path.join(self.proj, "A Test Page Book.proofproject"), encoding="utf-8") as f:
            pj = json.load(f)
        self.assertEqual(pj["textFormat"], "page-files")
        self.assertEqual(pj["rendered"], "rendered")
        self.assertEqual(pj["text"], files)                      # roman front matter first
        self.assertEqual(pj["pages"]["p001"], {"volume": "v1", "pdfPage": 12})
        self.assertEqual(pj["styles"], "styles.css")             # the renderer's CSS
        with open(os.path.join(self.proj, "rendered", "pages", "p001.txt.html"), encoding="utf-8") as f:
            self.assertEqual(f.read(), '<div class="tr"><p>The first page, with &lt;i&gt;italic&lt;/i&gt;.</p><p>A footnote.</p></div>\n')

    def test_apply(self):
        run(os.path.join(TOOLS, "proofproject.py"), PCONFIG, self.proj, "--book", self.book)
        b = P.Book(self.book, ["pages/p001.txt", "pages/p002.txt"], "page-files")
        def sug(id, key, f):
            p = b.by_key[key]
            src = b.texts[p.file]
            return {"id": id, "key": key, "label": p.label, "file": p.file, "status": "open", "at": "x",
                    "comment": "", "hash": p.hash, "original": src, "proposed": f(src)}
        with open(os.path.join(self.proj, "reviews", "ed.json"), "w", encoding="utf-8") as f:
            json.dump({"format": "proofreader-review", "version": 1, "reviewer": "Ed", "pages": {}, "suggestions": [
                sug("aaaa0001", "p001", lambda s: s.replace("first page", "First Page")),
                sug("aaaa0002", "p002", lambda s: s.replace("scan: 13", "scan: 14")),
                sug("aaaa0003", "p002", lambda s: s.replace("@p indent", "@q")),
            ]}, f)
        out = run(os.path.join(TOOLS, "apply_reviews.py"), PCONFIG, self.proj, "--book", self.book,
                  "apply", "aaaa0001", "aaaa0002", "aaaa0003", "--write")
        self.assertIn("applied aaaa0001 (clean)", out)
        self.assertIn("aaaa0002: refused", out)                 # header changed
        self.assertIn("aaaa0003: refused", out)                 # renderer rejects @q
        with open(os.path.join(self.book, "pages", "p001.txt"), encoding="utf-8") as f:
            self.assertIn("The First Page", f.read())


APP_BIN = os.environ.get("PROOFREADER_BIN") or os.path.join(
    ROOT, "app", "build", "Proofreader.app", "Contents", "MacOS", "Proofreader")


@unittest.skipUnless(sys.platform == "darwin" and os.access(APP_BIN, os.X_OK),
                     "needs the built app (app/build.sh) on a Mac, or PROOFREADER_BIN")
class SwiftAgreesWithPython(unittest.TestCase):
    """Book.swift must cut pages and fingerprint them exactly as tools/pages.py
    does (docs/formats.md). Runs the app's --dump-pages on both fixtures."""

    def check(self, config, expected):
        with tempfile.TemporaryDirectory() as d:
            run(os.path.join(TOOLS, "proofproject.py"), config, d)
            proj = next(os.path.join(d, f) for f in os.listdir(d) if f.endswith(".proofproject"))
            r = subprocess.run([APP_BIN, "--dump-pages", proj], capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
        got = [tuple(l.split("\t")) for l in r.stdout.splitlines() if l.strip()]
        with open(os.path.join(FIX, expected), encoding="utf-8") as f:
            want = [(k, v["label"], v["hash"]) for k, v in json.load(f).items()]
        self.assertEqual(got, want)

    def test_quarto_fixture(self):
        self.check(CONFIG, "expected-pages.json")

    def test_page_files_fixture(self):
        self.check(PCONFIG, "expected-pagefiles.json")


if __name__ == "__main__":
    unittest.main()
