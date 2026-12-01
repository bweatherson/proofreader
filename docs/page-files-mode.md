# Brief: page-files mode in the app (Swift)

For the agent working on `app/`. The Python side is done and tested (`tools/`, `tests/`); this is the Swift side, so the app can open the Ramsey edition (*The Foundations of Mathematics*), whose text is one file per printed page in its own block format, not Markdown.

**Who edits what.** This work touches `app/` only. `tools/`, `tests/`, `examples/` and `docs/formats.md` are being edited from another session; please leave them alone, or say so before changing them. Commit `app/` changes separately.

## What the exporter already does

```bash
python3 -I -B tools/proofproject.py examples/foundations-of-mathematics.json "$HOME/University of Michigan Dropbox/Brian Weatherson/page-proofs/ramsey-proof"
```

This makes a normal project folder, tested on the real book (292 pages), with:

- `"textFormat": "page-files"` and `"rendered": "rendered"` in the `.proofproject` file;
- `text` listing `edition/pages/p001.txt` … `p292.txt`, copied into the folder;
- `pages` mapping each key (`p051`) to its PDF page (`{"volume": "v1", "pdfPage": 74}`, from the file's `scan:` line);
- `rendered/edition/pages/p051.txt.html`, the page as HTML, made with Ramsey's own renderer (`edition/tools/build.py`) and wrapped in `<div class="tr">…</div>`;
- `styles.css`, the renderer's CSS, which is scoped to `.tr`;
- `guide.md`, from Ramsey's `CONTRIBUTING.md`.

The rules are in `docs/formats.md`, under "Page files". A page file looks like this:

```
page: 51
scan: 74
---
@left 4.0
(1) For <i>x</i> ≠ <i>y</i>
@table indent=10.9 width=81.2 gap=1 cols=l:0,r:20,l:78.4
F(<i>x</i>, <i>y</i>) is | <i>ϕx</i> . <i>ϕy</i> : ⊃ : … | : .
```

## Changes needed

1. **`Project.swift`.** Read `textFormat` (default `"quarto"`) and `rendered` (default `"rendered"`, resolved like the other paths).
2. **`Book.swift`.** When `textFormat == "page-files"`, each text file is one page:
   - key = the file name without its extension;
   - label = the first match of `^page:[ \t]*(\S+)[ \t]*$` (anchors match lines) in the text before the first `"\n---\n"`, else the key, with a warning;
   - start 0, end = the whole length; no notes; no context;
   - hash = `fingerprint(source, "")`, the same function as now;
   - chapter = `""`, or something cheap such as `"pp. 1–20"` if the overview needs a group label.
   
   Keep the Quarto path exactly as it is: its fingerprints are already saved in people's review files.
3. **`Session.swift`, `page()`.** For page files, `html` is the contents of `<rendered>/<file>.html`. If that file is missing, return the source, HTML-escaped, in a `<pre>`, with a one-line note that the page has not been rendered. Do not call pandoc.
4. **`Session.swift`, `preview()`.** The app cannot render an edited page file (the renderer is Python). Return the edited source, escaped, in a `<pre class="render-preview">`, with a line such as "Shown as text; the page will be rendered after the editor applies the change." This is a real limitation; don't try to port the renderer.
5. **`projectInfo()`.** Add `"textFormat"`, so `ui/review.html` can hide the footnotes editor for page files (they have no separate notes; footnotes are `@foot` blocks inside the page).
6. **`ui/review.html`.** Hide the notes field when `textFormat == "page-files"`. Use a monospace editor for page files, since their layout lines (`@table … cols=…`) matter. Nothing else should need to change; MathJax and Mermaid passes over the rendered HTML are harmless.

## How to check it

- **Fingerprints.** `tests/fixture/pagebook/pages/*.txt` with `tests/fixture/expected-pagefiles.json`, and the Quarto fixture `tests/fixture/book` with `tests/fixture/expected-pages.json`. The app must produce exactly these keys, labels and hashes. The simplest automatic check: a hidden command-line flag, say `Proofreader --dump-pages <project file>`, that prints `key<TAB>label<TAB>hash` for each page and exits, plus a Python test that runs it when the app has been built. Neither exists yet; adding the flag is worth doing now, while both formats are fresh.
- **The real book.** Export as above, open `~/University of Michigan Dropbox/Brian Weatherson/page-proofs/ramsey-proof/*.proofproject`, and look at p. 51 (aligned formula tables), p. 218 (tables), p. 225 (the scan offset changes after p. 222, so the scan should show printed p. 225), and pp. 6–7 (ruled truth tables). Mark a page correct, suggest an edit to one, then run
  `python3 -I -B tools/apply_reviews.py examples/foundations-of-mathematics.json "$HOME/University of Michigan Dropbox/Brian Weatherson/page-proofs/ramsey-proof" list`
  to see that the tools read what the app wrote. (Don't `apply --write` against the real Ramsey folder without Brian's say-so: another agent is working there.)
- **Money still works.** Open the *Money* project as before. Its pages should show no "changed since checked" that wasn't there before.
