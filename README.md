# Proofreader

A Mac app for checking a book's text against its page scans, one printed page at a time, plus the Python tools that prepare a book for it and bring proofreaders' corrections back into the text.

The book's text is Quarto/Pandoc Markdown with page markers like `[23]{#v1p23 .pagenum}`. Each proofreader works in a shared project folder (Dropbox, say), sees the scan beside the rendered page, and either marks the page correct or suggests a change. Each proofreader's work goes in their own file, so several people can share a folder without overwriting each other. The app never changes the text.

Written for the Quarto editions of Keynes's *A Treatise on Money* and *A Treatise on Probability*, and the page-file edition of Ramsey's *The Foundations of Mathematics* (`"textFormat": "page-files"`); nothing in it is specific to any of them.

## What is here

| | |
|---|---|
| `app/` | The macOS app (Swift, macOS 14+). `app/build.sh` builds `app/build/Proofreader.app` and a zip to share. |
| `tools/proofproject.py` | Makes or refreshes a project folder from a book and a small JSON config. |
| `tools/apply_reviews.py` | Reads every proofreader's suggestions, checks each against the current text, applies the ones you accept, and keeps a ledger. Also writes a per-page record of what has been checked. |
| `tools/pages.py` | The page cutting and fingerprints the tools share with the app. |
| `docs/guide-from-scans.md` | How to get a scanned book ready for editing: scans, page maps, OCR, cross-copy diff, agent correction, notation, checks, provenance; and which model for which step. |
| `docs/guide-from-gutenberg.md` | How to turn a Project Gutenberg text into a structured Quarto book (headings, cross-references, index, page numbers), with a way to estimate the effort first. |
| `tools/pg_triage.py` | Counts what drives that effort in a Gutenberg text (and its HTML) and gives a rough tier. |
| `docs/formats.md` | The project, review and ledger file formats, and the page-cutting and fingerprint rules. Read this before changing `Book.swift` or `tools/pages.py`. |
| `examples/` | Configs for the two Keynes books and the Ramsey edition. |
| `tests/` | `python3 -I -B -m unittest discover -s tests`. On a Mac with the app built, this also checks that the app and `tools/pages.py` give the same pages and fingerprints. |

## Building the app

```bash
cd app && ./build.sh
```

This needs Apple's command line tools (Swift) and pandoc. The app bundles its own pandoc, MathJax and Mermaid, so proofreaders install nothing. It is built for Apple silicon only, and signed ad hoc. The first time someone opens it, macOS blocks it: they go to System Settings > Privacy & Security and click "Open Anyway".

## A round of proofreading

```bash
C=examples/treatise-on-money.json        # or the book's own config
DEST=~/Dropbox/Proofreading/"A Treatise on Money"

python3 -I tools/proofproject.py $C --check        # problems only
python3 -I tools/proofproject.py $C "$DEST"        # make or refresh the folder
# proofreaders open DEST/*.proofproject in the app

python3 -I tools/apply_reviews.py $C "$DEST" status
python3 -I tools/apply_reviews.py $C "$DEST" list
python3 -I tools/apply_reviews.py $C "$DEST" show ea20
python3 -I tools/apply_reviews.py $C "$DEST" apply --clean           # dry run
python3 -I tools/apply_reviews.py $C "$DEST" apply --clean --write
python3 -I tools/apply_reviews.py $C "$DEST" reject c0mm --reason "as printed"
python3 -I tools/apply_reviews.py $C "$DEST" done 5ta1 --note "fixed by hand"
python3 -I tools/apply_reviews.py $C "$DEST" provenance --out review/provenance.tsv

python3 -I tools/proofproject.py $C "$DEST" --text-only     # proofreaders see the fixes
```

`apply` writes to the book's own text files, never to the copies in the project folder or to the reviewers' files, and only with `--write`. It refuses any change that would add, remove or reorder a page marker. Each suggestion is in one of these states:

- **clean**: the page is as the proofreader saw it.
- **moved**: the page has changed since, but the edit can be rebased onto it.
- **stale**: the edited passage has changed; do it by hand, then `done`.
- **already**: the page already reads as proposed.
- **comment**: a comment with no edit.
- **missing**: the page no longer exists.

## Config

See `examples/treatise-on-money.json`. Paths are relative to the book's folder (`book`), or to the config file. `volumes[].pdf` is the scan in the book's folder, and `scan` is its name in the project folder. `markerPrefix` + `pdfOffset` map `v1p23` to PDF page 23 + offset; `pagemap` lists the pages that rule doesn't cover. Full details are in `tools/proofproject.py` and `docs/formats.md`.

## Scans

The project folder holds the full scan PDFs. Share it only privately, with the people proofreading. This repository holds no scans, and `.gitignore` keeps PDFs and project folders out.

## Known gaps

- The app does not read the project's `mathjax` setting yet. *Probability* needs it, for `\text{\textit{…}}`.
- The app does not read the ledger, so a proofreader still sees their own applied suggestions as open. The page itself shows "changed since checked".
- Page-files books (the Ramsey edition) show their pages as ready-made HTML, so a proofreader's edit is previewed as plain text until the editor applies it and re-exports.
- The app's own window has not yet been tried on a page-files book: mark a page, suggest an edit, then run `apply_reviews.py … list`.
- No licence has been chosen yet.
