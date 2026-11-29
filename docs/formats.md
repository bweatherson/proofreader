# File formats

Three files make up a proofreading round. The app (Swift) and the tools (Python) both read and write them, so these rules are a contract: change one side and the other must change too, and `tests/` checks that they agree.

All three are UTF-8 JSON.

## The project folder

```
<Title>.proofproject   the project file (below)
scans/                 the scan PDFs
text/...               a copy of the book's text files, at the paths the project lists
styles.css             optional: the book's stylesheet, applied to the rendered page
guide.md               optional: the proofreaders' guide, shown from the Guide button
reviews/<name>.json    one review file per proofreader (below)
```

`tools/proofproject.py` makes and refreshes it. The folder is meant to be shared privately (Dropbox, say), because it holds the scans. The app never writes anything except the opening proofreader's own review file.

## Project file (`*.proofproject`)

```json
{
 "format": "proofreader-project",
 "version": 1,
 "title": "A Treatise on Money",
 "author": "John Maynard Keynes",
 "volumes": [
  {"id": "v1", "label": "Vol. I", "scan": "scans/Vol. I.pdf",
   "markerPrefix": "v1p", "pdfOffset": 25}
 ],
 "text": ["text/preface.qmd", "text/vol1/ch01.qmd"],
 "pages": {"v1pv": {"volume": "v1", "pdfPage": 12}},
 "styles": "styles.css",
 "guide": "guide.md",
 "reviews": "reviews",
 "scanCrop": "largest-image"
}
```

| Key | Required | Meaning |
|---|---|---|
| `format`, `version` | yes | `"proofreader-project"`, `1` |
| `title`, `author` | | Shown in the window |
| `volumes` | yes, ≥ 1 | `id`, `label`, `scan` (path to its PDF). Optional `markerPrefix` + `pdfOffset`: a page id made of the prefix and an arabic number *n* is on PDF page *n* + `pdfOffset` |
| `text` | yes, ≥ 1 | Text files in reading order, relative to the folder |
| `pages` | | Explicit page id → `{volume, pdfPage}` (1-based). Checked before the volume rules |
| `styles`, `guide`, `reviews` | | Paths; `reviews` defaults to `reviews` |
| `scanCrop` | | `"largest-image"` (default) shows only the page's largest embedded image, dropping library stamps and watermarks; anything else shows the whole PDF page |
| `textFormat`, `rendered` | | `"quarto"` (default) or `"page-files"`; for page files, the folder of ready-made HTML (below) |
| `mathjax` | | Written by `proofproject.py` for books that need extra MathJax packages. **Not yet read by the app.** |

Paths may be absolute. Unknown keys are ignored.

## Text files and pages

The text files are Quarto/Pandoc Markdown. A page begins at its marker:

```
[23]{#v1p23 .pagenum}
```

The bracketed text is the printed page label (`23`, `vii`); the id (`v1p23`) is the page's key everywhere else. The marker regex is

```
\[([^\]\s]+)\]\{#([A-Za-z0-9_.:-]+) \.pagenum\}
```

How a file is cut into pages (`Book.swift`, `tools/pages.py`):

1. **Body.** YAML front matter (`---` … `---` at the very start) is skipped. The body ends at the first footnote definition, a line starting `[^label]:`. Everything after that is the notes section.
2. **Cuts.** Each marker in the body is a cut, at the marker's position, with two exceptions. If the marker's line starts with `|` (a pipe table), the cut moves to the start or end of the whole table, whichever leaves more of the table's lines on one page. If the text before the marker on its line is only a list prefix (`- `, `1. `, spaces), the cut moves to the start of the line. A cut that would fall before the previous one stays at the marker.
3. **Pages.** A page runs from its cut to the next cut; the first page starts at the body's start (so it carries the chapter heading); the last ends at the body's end.
4. **Footnotes.** Each definition, from its `[^label]:` to the next definition or the end of the file, belongs to the first page whose text contains `[^label]`. If none does, it goes to the page whose key is a prefix of `label + "n"` (the `v1p6n1` convention), with a warning.
5. **Offsets.** The app counts in UTF-16 units and Python in code points; the substrings are the same. Line endings are normalised to `\n` before cutting.

### Page files (`"textFormat": "page-files"`)

For books whose text is one file per printed page in a format of their own (the Ramsey edition's `pages/pNNN.txt`). The project file then has

```json
 "textFormat": "page-files",
 "rendered": "rendered",
```

- Each text file is exactly one page. Its **key** is the file name without its extension (`p051`). Its **label** is the value of the first line matching `^page:[ \t]*(\S+)[ \t]*$` in the header, the part of the file before the first `\n---\n`; failing that, the key.
- The page's **source** is the whole file (line endings normalised to `\n`). It has no notes; the fingerprint is `fingerprint(source, "")`.
- The rendered view is a ready-made HTML fragment at `<rendered>/<text path>.html` (for `edition/pages/p051.txt`, `rendered/edition/pages/p051.txt.html`), written by `proofproject.py` using the book's own renderer. The app shows it as is; it does not run pandoc.
- The scan location comes from the project's `pages` map as usual. `proofproject.py` fills it from each file's `scan:` line.

### Fingerprint

```
fingerprint = first 12 hex digits of SHA-1( source + "\n\0\n" + notes )
```

- `source` is the page's text, cut as above, unchanged.
- `notes` is each of the page's definitions with trailing newlines removed and one `\n` added, joined with `\n`, then stripped of leading and trailing newlines.

A mark or suggestion saved with a fingerprint that no longer matches is "changed since checked".

## Review file (`reviews/<slug>.json`)

One per proofreader. The slug is the proofreader's name, lower-cased, with each run of non-letters-or-digits turned into one `-` and leading and trailing ones dropped ("Brian Weatherson" → `brian-weatherson`).

```json
{
 "format": "proofreader-review",
 "version": 1,
 "reviewer": "Brian Weatherson",
 "pages": {
  "v1pv": {"status": "correct", "hash": "4c1006592a0a", "at": "2026-11-29T09:44:59-05:00"}
 },
 "suggestions": [
  {"id": "ea200d72", "key": "v1p5", "label": "5", "file": "text/vol1/ch01.qmd",
   "status": "open", "at": "2026-11-28T15:36:01-05:00",
   "comment": "'used' belongs on the next page", "hash": "17587bdfdf59",
   "original": "…page source as it was…", "proposed": "…page source as proposed…",
   "original_notes": "…", "proposed_notes": "…"}
 ]
}
```

- `pages`: a page is present only while marked correct; un-marking removes it.
- `suggestions[].id`: 8 lower-case hex characters, random. Unique within a file; `tools/` keys them by `<slug>:<id>`.
- `original`/`proposed` appear only if the page text was edited; `original_notes`/`proposed_notes` only if its footnotes were. A suggestion with neither is a comment.
- `status` is `"open"`; the app lets a proofreader withdraw an open suggestion, which deletes it.
- Times are ISO 8601 with the local offset.

The app writes the file atomically and only ever its own. Nothing else writes to `reviews/`.

## Ledger (`applied.json`, in the book's repository)

Written by `tools/apply_reviews.py`, never by the app.

```json
{
 "format": "proofreader-applied",
 "version": 1,
 "entries": {
  "test-a:ea200d72": {"status": "applied", "how": "clean", "reviewer": "Test A",
                      "key": "v1p5", "file": "text/vol1/ch01.qmd", "by": "weath",
                      "hash_before": "17587bdfdf59", "hash_after": "46084bede2b8",
                      "comment": "…", "at": "2026-11-29T14:50:32-05:00"}
 }
}
```

`status` is `applied`, `rejected` (with `note`, the reason) or `done` (dealt with by hand, with `note`).
