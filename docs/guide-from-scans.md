# Guide 1: Getting a scanned book ready for editing

For anyone, human or model, starting a new edition from page scans. It is written from what was actually done on Ramsey's *Foundations of Mathematics* (DLI scans on archive.org, ABBYY OCR, aimed at Project Gutenberg) and Keynes's *Treatise on Money* (HathiTrust scans, Google OCR, a Quarto book). Where something went wrong on those books, this guide says so, because those are the places the next book will go wrong too.

"Ready for editing" means: a text in which every printed page is marked, the prose matches the scan closely enough that a human proofreader is checking rather than retyping, notation and tables have been rebuilt from the images, and every doubtful reading is in one list for the editor. It does not mean proofread. Keep those two words apart in every file you write (see step 9).

The house conventions (match the plates; correct printing and scan faults silently; keep plate misprints with a Transcriber's Note; editor decides line-end hyphens; close up space before ; : ? !; closed em dashes; keep formula spacing) are in the *Editing workflows* doc (https://claude.ai/artifact/N8R5L8maGibUuPLuXKh174). This guide assumes them and does not restate them.

## The steps at a glance

| # | Step | Who or what | Typical effort (300-page book) |
|---|------|-------------|------|
| 0 | Check copyright and what already exists | Human | 1 hour |
| 1 | Choose the scan and find second copies | Human, with a model searching | 1–2 hours |
| 2 | Map printed pages to scan pages | Script, model checks the odd places | half a day |
| 3 | Parse the OCR into structured data | Script (written once per OCR format) | half a day the first time |
| 4 | Build a first draft (page markers, headers stripped, hyphens, footnotes, paragraphs) | Script | 1–2 days the first time; less after |
| 5 | Cross-copy diff | Script, then model or human on the flagged items | 1 day |
| 6 | Page-by-page correction against the image | Model, many in parallel | the bulk of the machine work |
| 7 | Notation, tables, figures | Strongest model, then human | from nothing to several days, depending on the book |
| 8 | Mechanical checks | Script | an hour to write, seconds to run |
| 9 | Provenance and queries | Model writes, human decides | ongoing |
| 10 | Hand over to proofreaders | Proofreader app tools | an hour |

## 0. Before anything: copyright, and has someone done it already?

- **US status.** A work published in year Y enters the US public domain on 1 January of Y + 96 (for 1927–1977 works). Ramsey (1931) is free from 1 January 2027; renewal records do not matter for that date. Gutenberg will not accept anything before then, and the clearance team wants the title page and verso *of the copy you transcribed*, so the scan you choose in step 1 ties you to one printing.
- **Already done?** Check Project Gutenberg, Distributed Proofreaders' in-progress list, Wikisource, and HathiTrust full-text. If Gutenberg already has the book, you are in Guide 2, not this one. (*Probability* turned out to be Gutenberg #32625, which saved weeks.)
- **Scan terms.** Note the terms of each source. DLI scans on archive.org state no licence; Google and HathiTrust ask that scans and OCR not be re-hosted. The rule on all books so far: **never commit or publish scans, OCR files or crops**; share them only privately with proofreaders. Put `source/`, `*.pdf`, `*.gz` and image crops in `.gitignore` before the first commit.

## 1. Choose the scan, and find second copies

- Prefer the scan with the cleanest OCR and the clearest page images, from the printing you want to clear with Gutenberg. Look at the densest page (a formula page, a footnote-heavy page) before choosing, not page 1.
- **Find every other independent scan.** This was the single most useful thing on Ramsey. Two further copies (Delhi University via DLI, and Google Books) gave an independent check that found 332 near-certain OCR errors (step 5). Check that a "second copy" really is independent: archive.org item `in.ernet.dli.2015.218361` turned out to be the same page images as ours with older OCR. Compare a few page images, not just the metadata.
- *Money* was done from one copy only. That is its main weakness, and nothing done later (including agent proofreading) substitutes for it.

## 2. Map printed pages to scan pages

Write `pagemap.json`: printed page label to scan (PDF) page. Do not trust a single offset. On Ramsey the offset is −5 in the roman front matter, −23 to scan p. 222, and −25 after, because scan pp. 223–224 repeat 221–222. *Money*'s two volumes each have their own offset, and HathiTrust's PDF adds a colophon page. Check by looking at the folio on the first page, the last page, and every place the offset changes; a model reading the page images can do this quickly if told exactly which pages to look at.

Note also the blank pages, library stamps, publisher's catalogues and series lists, which are dropped.

## 3. Parse the OCR into structured data

Use the richest OCR the source offers: ABBYY XML (archive.org's `_abbyy.gz`) or hOCR has per-word boxes, font size, italic and bold, and confidence; a plain `djvu.txt` or HathiTrust's per-page `.txt` has none of that. *Money*'s Google OCR had no layout, so its build script had to recover paragraph breaks, footnotes and block quotes by aligning each OCR line with word boxes extracted from the PDF (`pdftotext -bbox`). That works, but it was the most fragile code in the project. If the only OCR is poor, consider running your own (Tesseract with hOCR output) to get boxes.

Output one JSON structure per page: blocks, lines, runs with style flags, box and font size. Ramsey's `scripts/parse_abbyy.py` is the model.

## 4. Build the first draft

A script, not a model, should do all of this, and log every decision it could not make (Money's `build-report-v1.md` is the pattern):

- **Page markers** before the first word of each page; if a word is hyphenated across the page break, after the whole word. (Money's first version put them one word late, and lost them when a page opened with a heading.)
- **Strip running heads, folios and signature marks** ("VOL. I 2 A"). Running heads misread by OCR ("Bk. П") will leak through; search for them.
- **Footnotes** by font size and position, linked to their reference marks. OCR often reads a superscript marker as a letter or drops it; the script should place unmatched notes at the end of the page and log them for step 6. Expect notes that run onto the next page.
- **Paragraphs** from indentation (Money) or from the OCR's paragraph blocks (Ramsey).
- **Line-end hyphens**: join only where the joined word is attested mid-line in the book itself; otherwise keep the hyphen and **log every case**. Ramsey's draft joined words silently and had to rebuild the list later, because the editor decides these.
- **Em dashes** read as hyphens are restored by rule (`State-is` to `State—is`) and logged.
- **Display material** (equations, tables, diagrams) is fenced off as "unreconstructed" blocks for step 7, not left as garbled prose.
- **Escape Markdown traps**: literal `$`, and paragraphs starting "(1)", "(a)", "I." or "A.", which Pandoc turns into lists.

**Protect hand edits from the start.** Every generated file carries a status (`status: ocr`), and the build script overwrites only files still at that status. Ramsey's `seed_pages.py` never overwrites an existing page file without `--force`. Decide this before anyone edits anything; *Probability*'s converter overwrites every chapter and nothing stops it.

**Choose the source format now**, because changing it later is expensive:
- Quarto Markdown chapters with `[23]{#v1p23 .pagenum}` markers and footnote labels like `[^v1p6n1]` (volume, page, note) suit prose books and books whose maths is ordinary TeX. Money's label scheme survives re-chunking; per-chapter `[^1]` does not.
- One file per printed page in a block format (Ramsey's `@p`, `@table`, `@left`, `<sic>`, `<neg>`) suits books whose notation depends on alignment that Markdown cannot hold (*Principia*-style dotted formulas in columns). It costs a custom renderer.

## 5. Cross-copy diff

If you have second copies, align the words of your OCR with each of them page by page (Ramsey's `scripts/diff_sources2.py`: difflib on lowercased words). A word of yours that neither other copy supports is "unsupported"; where the two others agree with each other against you, it is very probably your error. On Ramsey this gave 1,473 items on 292 pages, of which 332 were consensus. Corrections go in a log with reasons (`fixes_log.json`) and are applied by script, so they can be re-applied when the draft is rebuilt.

Be clear about what this cannot see: an error all three OCRs share (notably every φ, ψ and logical symbol), and a wrong letter that makes a real word where the other copies disagree among themselves (837 such items on Ramsey were not reviewed). It is a strong filter for prose, and useless for notation.

Cut line crops of the flagged items into contact sheets (`make_sheets.py`) so whoever checks them looks at the image, not the OCR.

## 6. Page-by-page correction against the image

This is where most model time goes. Each worker gets a fixed set of pages (a chapter is a good unit), the page images (and a zoom tool for small type: Money's `pagezoom.py PAGE TOP BOTTOM`), the conventions, and a short list of hard rules:

- Correct what differs from the scan. Do not modernise, regularise or "improve" spelling, punctuation or capitalisation. Models drift towards this, and the diff in step 5 cannot catch an error a model *introduces*.
- Never delete, add or renumber page markers. Edit only the files assigned.
- Real doubt goes in an inline `<!-- CHECK p. 57: ... -->` (or a queries row), with the best reading left in the text. Not for things the scan settles.
- Set the file's status to `in-progress` before the first edit.
- Report what was changed and every CHECK.

Then check the workers, not just the pages. On *Money* every page was agent-corrected, then a checker script ran and a few pages were spot-checked against the image. That is a reasonable pipeline, but its output is "machine-checked", and the human review that followed is what makes it proofread.

Known failure modes from these books, worth putting in the worker's brief:
- Footnote markers read as letters, or lost; notes that continue across a page break garbled.
- Subscripts read as punctuation (P₂ as "P.", I₁ as "I,"), Π read as "II".
- Block quotations coming out as one `>` paragraph per printed line.
- Footnotes containing maths or lists turning into `>` quotes in the body.
- A > that is really a heavy ≥ (Ramsey p. 51 was got wrong at first; the Delhi copy settled it).
- Hatted letters (x̂ against ẑ), Latin a against Greek α in the same fount, primes against apostrophes. These are not model errors so much as genuinely hard readings; they belong in the queries list.

## 7. Notation, tables and figures

Rebuild every fenced-off display from the image, not from the OCR. On Ramsey the notation pages (about 80 of 292) were transcribed from the images entirely, densest first; on Money all equations, 64 tables, the Ch. 1 trees (as Mermaid) and the Ch. 20 graphs (as SVG) were rebuilt. Rules that saved trouble:

- One table, one pipe table, even when OCR split it into many fragments; delete all the fragments.
- A chart redrawn from the scan gets a bracketed editorial note saying it is redrawn and approximate.
- A table interrupting a paragraph in print goes after the paragraph.
- If the book is bound for Gutenberg, every formula needs a plain-text form. Decide the Unicode conventions (which phi, U+03D5 or U+03C6; how negation bars render in text) on a pilot of three hard pages before transcribing eighty.

This is the step where a weak model costs most (see model advice below).

## 8. Mechanical checks

Write a checker before step 6, and run it after every batch (Money's `scripts/check.py`, Ramsey's `build.py --check`): one marker per page, in order, no gaps; every footnote reference has a definition and vice versa; no leftover "unreconstructed" blocks; maths renders without MathJax errors; index links resolve. Run it in CI. It catches the damage a careless edit does, which no amount of reading catches reliably.

## 9. Provenance and queries

- **Per-page provenance**, not per-chapter. Ramsey's `provenance.tsv` and `QUERIES.md` §0 say, for every page, whether it was read against the scan, OCR repaired where flagged, or OCR only (160 / 69 / 63). Money's `status: proofread` meant "agent-checked", which is not what the word says; use `machine-checked`. A Gutenberg submission needs you to know which pages a person has read.
- **One queries list** (Ramsey's `queries.tsv` → `QUERIES.md`: id, pages, DECIDE / CHECK / FYI, text). Inline CHECK comments are convenient for workers but leave no record once resolved; harvest them into the list.
- **Misprints** are marked, not decided: `[printed]{.sic .query corr="..."}` in Quarto, `<sic c="...">` in page files. The editor decides plates (keep, list in the Transcriber's Note) against printing or scan fault (correct silently). A second copy of the same printing is the best evidence.

## 10. Hand over to proofreaders

The Proofreader app (`~/Documents/proofreader`) shows the scan beside the rendered page. `tools/proofproject.py CONFIG DEST` makes the shared folder; `tools/apply_reviews.py` brings suggestions back. Write the per-book config (volumes, `markerPrefix`, `pdfOffset`, `pagemap`) and a short `review/guide.md` for proofreaders; Money still lacks the latter. Budget human time honestly: at 10–15 minutes a page, a 300-page book is 50–75 hours of reading, and that, not the machine work, is the bottleneck.

## Which model for which step

What the record shows: the git commit trailers name **Sonnet 5.5** for *Money*'s "Build and proofread Volume II and Keynes's Index" (the agent page correction, 64 tables, the equations, the 1,245-entry index) and for resolving its CHECK questions, and for Ramsey's punctuation pass. **Opus 5.5** is named for *Probability*'s converter, the Proofreader tools and the misprint work. *Money* Volume I and most of Ramsey's page work have no model recorded. Nobody has yet measured the error rate of any of this against a human read, so Sonnet's Volume II is evidence that Sonnet *can* run the whole pipeline, not yet evidence of how well. The advice below is a judgement, plus a cheap way to replace the judgement with a measurement.

Two habits would make the next book's record better: put the model in every commit trailer (most sessions already do), and record in the provenance file which model corrected each page.

Prices per million tokens (input / output, from Anthropic's table as of November 2026): Haiku 5.5 $0.10 / $0.50; Sonnet 5.5 $2 / $10; Opus 5.5 $4 / $20. A page image is roughly 1,500 input tokens. Correcting a 300-page book page by page is of the order of $10–40 on Opus with thinking, half that on Sonnet, and well under a dollar on Haiku. Under a subscription the constraint is usage limits rather than dollars, but the ratios are the same. Either way, the model cost is small next to proofreader time: if a cheaper model leaves even one extra error per ten pages that a human then has to find, it has cost more than it saved.

| Step | Recommendation | Why |
|---|---|---|
| 0–1 Copyright, finding copies | Sonnet | Search and reading catalogue records; judgement about "independent copy" needs a look at images, which Sonnet does fine |
| 2 Page map | Script; Sonnet to read folios at the change points | Simple vision task on a few pages |
| 3–5 Writing the parser, draft builder, diff | Sonnet for straightforward scripts; Opus for the layout-recovery code (Money's line alignment) | The alignment heuristics were the hardest code in the project |
| 5 Checking flagged diff items on crops | Sonnet; Haiku plausible | Short, well-posed choice between two or three readings shown in a crop |
| 6 Prose correction against the image | **Sonnet**, after calibration. Haiku only if calibration shows it does not introduce errors | High volume, so this is where the choice matters. The risk with smaller models is not missed errors (the human pass catches those) but *introduced* ones: modernised spellings, smoothed punctuation, a misread made confidently, which look right and survive |
| 7 Notation, tables, figures | **Opus** (or the strongest available), at high effort | Ramsey's ≥/>, x̂/ẑ, α/a and negation-bar readings were hard even for Opus; tables need every figure right; Haiku should not do this |
| 8 Checker | Script | No model should be in this loop |
| 9 Queries, misprint evidence | Opus to assemble the evidence; the editor decides | Structural and editorial judgement |
| Orchestration (splitting work, checking workers' reports) | Opus | Catching a worker that quietly broke the rules is a judgement task |

**Calibrate before choosing for step 6.** *Money* is already a natural experiment: as human review in the app proceeds, compare the error rate on Volume II pages (Sonnet) with Volume I pages, and see whether the errors differ in kind (missed against introduced). Beyond that, you now have ground truth: Ramsey's 160 pages read against the scan, and Money pages a human has marked correct in the app. Take ten such pages (mix plain prose, footnotes, a table), give each candidate model the raw OCR, the image and the same brief, and diff its output against the corrected text. Count separately (a) errors it left, (b) errors it introduced, (c) CHECKs it raised that were real. An hour's work answers the Haiku question with evidence. If Haiku's (b) is near zero, use it for prose-only pages and send everything else to Sonnet or Opus.
