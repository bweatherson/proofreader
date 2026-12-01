# Guide 2: Getting a Gutenberg text ready for a Quarto book

For anyone, human or model, taking a book that Project Gutenberg already has and making a proper Quarto book of it: real headings, chapters as files, footnotes as footnotes, and working cross-references (to chapters, sections, pages, and from an index), rendering to HTML and PDF.

The proofreading is already done in this case; Distributed Proofreaders' texts are good. The work is *structure*, and how much of it there is varies more than anything else in this project. For some books it is an afternoon. For others the structure that matters (section numbers, "see p. 123", an index) is present only as words, and turning it into links needs information the Gutenberg file does not have. So the first job is to find out which kind of book you have, before promising anything.

## What *Probability* was, and was not

*A Treatise on Probability* (Gutenberg #32625) was converted from Gutenberg's **LaTeX** file, not its plain text. That file was unusually rich: Distributed Proofreaders had already encoded the structure as macros. It had `\Chapter` and `\Paragraph` for Keynes's numbered sections, `\Chapref` for chapter references, folio comments giving every 1921 page break, and 1,034 `\index{}` entries tied to their pages. `tools/convert.py` (1,500 lines) rewrote those macros into plain LaTeX, ran Pandoc chapter by chapter, and rebuilt the subject index with live page links.

So *Probability* was the easy case for structure, made laborious by the maths and the DP macros. The usual case is different: a plain-text (or plain HTML) file where "CHAPTER IV" is a line in capitals, Keynes's "§ 12" is two characters in a sentence, page references point at a printed book whose page breaks are not in the file, and the index is a list of words and numbers. The same book from its plain text would have been a much bigger job: tier C on the scale below, by the triage script's own estimate.

What *Probability* still teaches (the first two were problems in the edition until 29 November 2026; the rest still are):

- **Cross-reference heuristics fail quietly.** The § linker looks for a chapter link just before the § sign. "Chapter XIV., §§ 4 and 8" has a comma in between, so the regex misses it, and the link goes to § 4 *of the current chapter*. That happened twice in the 83 § links (ch05 to ch14, ch17 to ch16), and the second number in "§§ 4 and 8" was never linked. Nothing flagged it; it was found by reading. Both are now fixed in `convert.py`. Every automated linker needs an independent check (see step 6).
- **Anchors must be unique across the book.** Section anchors were `#s1`, `#s2`, … in every chapter, so 22 ids were duplicated across files. That is harmless in Quarto's HTML (one page per chapter) and breaks a PDF build, where the whole book is one document. They are now `#ch05-s4`; use that form from the start.
- **Never let a converter overwrite edited files.** Re-running `convert.py` overwrites every chapter. Either freeze the output as the source after the last run and retire the converter, or protect files with a status field (Money's `status: ocr` pattern).
- **Pin Pandoc.** Different Pandoc versions wrote different maths environments (`gather*` against `gathered`). Use Quarto's bundled Pandoc (`quarto pandoc`) for conversion too.
- **Keep misprints visible.** DP's `\DPtypo{printed}{corrected}` silently corrected 84 misprints. The edition now keeps the printed form as a `.sic` span and lets the editor decide each in `editorial/misprints.tsv`. In a plain-text file, DP corrections are usually listed only in a Transcriber's Note at the end, or not at all.
- **Configure PDF from the start.** *Probability* has only an HTML format; a stray `index.typ` suggests a Typst attempt. Adding PDF late is when the duplicate ids and the inline page numbers (no `pagenum` filter) surface.

## Step 1. Get every format Gutenberg has, and pick the richest

From the book's page, `https://www.gutenberg.org/ebooks/NNNN`, download everything: the plain text, the HTML (`-h.htm` or the zip with images), and for maths books look for a TeX source (`NNNN-t.tex`, or a `-t.zip`). For DP productions, also check whether the project page or the Gutenberg file list keeps the proofing source. **Prefer, in order: TeX, then HTML with page-number spans, then plain HTML, then plain text.** DP's HTML usually marks headings as `<h2>`, footnotes as anchors, and often page numbers as `<span class="pagenum" id="Page_23">`. That is most of the structure you need, and it is lost in the plain text.

gutenberg.org has been unreachable from Claude's sandboxes and from this project's device shell (late November 2026). Download by hand if so, and put the files in `source/`.

Also note the **source edition**. Gutenberg's header or the Transcriber's Note sometimes names it, and often (especially in older texts) does not. If you want page numbers or a linked index, you must know which printing they refer to.

## Step 2. Triage: how big is this job?

Run the triage script on the plain text, and the HTML too if there is one:

```bash
python3 -I ~/Documents/proofreader/tools/pg_triage.py source/pgNNNN.txt source/pgNNNN-h.htm
```

It counts the things that drive the effort and prints a tier with reasons. The counts are pattern matches, so read the "e.g." column to see whether they caught the right things. It was tested on a plain-text rendering of *Probability* made for the purpose, not on a real Gutenberg file, because Gutenberg was unreachable; check its output against a quick read on the first real book and adjust the patterns.

What drives the effort, roughly in order of cost:

| Feature | Cheap when | Expensive when |
|---|---|---|
| Page numbers | in the HTML as `pagenum` spans, or not wanted | wanted (for citation or an index) but absent: then page breaks must come from a scan of the right edition, which is Guide 1's step 2 and part of step 4 |
| Index | none, or the HTML already links it | present with page numbers, and no page breaks in the file: cannot be linked without them |
| Page references in text ("see p. 123") | few | many, and no page breaks |
| Section and chapter references ("§ 12", "Chapter IV") | headings are regular and numbering is unique | numbering restarts per chapter (Keynes), references omit the chapter ("§ 4 above"), or ranges ("§§ 4–8") |
| References to numbered items (propositions, equations, theorems) | none | many, especially in a formal book where "(49.1)" or "*10.1" is the whole argument |
| Headings | one consistent form, `<h2>` in the HTML | several forms, or headings only as capitals or centred lines |
| Footnotes | linked in the HTML, or `[1]` pairs that match | notes gathered at chapter or book end, symbols (* † ‡) restarting per page, notes inside notes |
| Maths | none, or TeX source exists | plain-text maths (`x^2`, `[Formula: ...]`, ASCII fractions): must be rebuilt as TeX, which in practice means from a scan |
| Tables | HTML tables | ASCII-art tables in plain text |

The tiers, and what they have meant in practice:

- **A, hours.** HTML or TeX with headings and footnotes marked, few or no internal references, no index (or an index already linked). Split into chapters, convert, write `_quarto.yml`, check. Most literary texts are here.
- **B, a day or two of agent time.** Regular text headings, consistent footnotes, a moderate number of chapter or section references in a few predictable forms, page numbers either present or not needed.
- **C, several days, and the editor's time.** Many page references or an index, without page breaks in the file; numbered sections and propositions referenced in varied forms; plain-text maths. *Probability* from its plain text would be here.
- **D, treat it as a scan project.** The source edition is unknown or does not match the one you want, the maths is not recoverable from the text, or the page structure must be rebuilt from scans anyway. Then Gutenberg's text becomes a high-quality "second copy" for Guide 1's cross-copy diff rather than the source.

Before committing, do a **ten-page pilot**: take a hard stretch (a chapter with many references and notes) through every step below. Time it. Multiply. This is more reliable than any score.

## Step 3. Decide the conventions before converting

Write them in the book's README, once:

- **File layout**: one `.qmd` per chapter (plus preface, notes, bibliography, index, Transcriber's Note), and `part:` entries in `_quarto.yml` for the book's parts.
- **Ids**, unique across the book: chapters `#ch-5`; numbered sections `#ch05-s4`; pages `#p123` (one volume) or `#v1p123`; footnotes `[^ch05n3]` or, with page numbers, `[^p65n1]`; numbered items `#prop-49-1`. Decide how ids look before writing any linker.
- **Page markers**, if any: `[65]{#p65 .pagenum}`, with a Lua filter that sets them in the margin in HTML and PDF (Money's `scripts/pagenum.lua` already does both).
- **Misprints**: DP's corrections as `[printed]{.sic corr="corrected"}`, the editor deciding each, a generated Transcriber's Note.
- **Headings**: chapter number as Quarto's numbering or as text in the heading; author's section numbers kept as text (`[**4.**]{#ch05-s4 .paranum}`) when they are run-in paragraph numbers rather than headings.
- **Quarto features**: avoid Quarto-only constructs (callouts, shortcodes, `@fig-` cross-refs) in the body if a Gutenberg or plain-text build might follow. Plain Pandoc links (`[Chapter XIV](ch14.qmd)`, `[§ 4](ch14.qmd#ch14-s4)`) work in HTML and PDF.

## Step 4. Convert and split (mechanical)

- Strip the Gutenberg header and licence (keep the licence text out of the book, but record the eBook number and date in `index.qmd`).
- From HTML or TeX: convert with `quarto pandoc` to Markdown, splitting at chapter headings. From plain text: write a splitter keyed on the heading forms the triage found; **log every line it treats as a heading** and read the log, because a line of capitals in a quotation will be caught too.
- Footnotes: rebuild as Pandoc notes, with the ids decided in step 3. Pair references and definitions by script and report every unpaired one.
- Italics: DP plain text marks them `_like this_`; convert to `*like this*`. Small caps are often in capitals; restore `[Word]{.smallcaps}` where the book uses them.
- Make it idempotent and protective: running the converter twice gives the same files, and it refuses to overwrite a file not marked as generated.

## Step 5. Add structure (where the judgement is)

In this order, because each depends on the one before:

1. **Anchors.** Put an id on every target: chapter headings, section numbers, page markers, numbered propositions and equations, notes.
2. **Page breaks**, if wanted and absent. Align the Gutenberg text with the OCR of a scan of the source edition (difflib on words, as in Ramsey's `diff_sources2.py`) and carry each scan page break into the text. This is the expensive step, and it needs the right edition.
3. **Cross-references.** Write a linker for each reference form, in the narrowest way that works: "Chapter XIV" → that chapter; "§ 4" → current chapter only when no chapter is named within the same clause; "§ 4 of Chapter XIV", "Chapter XIV, § 4", "§§ 4 and 8 of …" → that chapter, each number linked; "p. 123" → `#p123`. Leave unresolved references unlinked, and list them.
4. **Index.** Parse entries into levels, link each page number to its page marker, and keep the printed order. Every link must resolve.

## Step 6. Check

A checker script, run in CI, that fails the build when:
- an id is duplicated anywhere in the book, or a link points to an id that does not exist;
- page markers are out of order or missing;
- a footnote reference has no definition, or the reverse;
- the PDF build fails (render both formats every time).

And a **review list for the linker**, which a script cannot judge: every reference linked to the current chapter when another chapter is named nearby; every `§§` range where only the first number is linked; every reference left unlinked. On *Probability* such a list would have caught both misrouted links in a minute. Have a person read it, or a strong model with the text in front of it.

## Which model for which step

*Probability*'s converter was written in Opus sessions (by the commit trailers), and there is no comparison with a smaller model, so, as in Guide 1, this is judgement rather than measurement. Prices as of November 2026 (input / output per million tokens): Haiku 5.5 $0.10 / $0.50, Sonnet 5.5 $2 / $10, Opus 5.5 $4 / $20. Most of this work is writing and running scripts, so token costs are small whichever model you pick; what differs is how often the model writes a linker that is subtly wrong.

| Step | Recommendation | Why |
|---|---|---|
| 1 Getting files, noting the edition | Haiku or Sonnet | Clerical |
| 2 Triage and reading its output | Sonnet | Running a script and checking examples |
| 2 Pilot and estimate | Opus | Judging what the book's reference system really is, and where it breaks, is the hardest judgement in the whole job |
| 3 Conventions | Opus drafts; the editor decides | Decisions that are expensive to change |
| 4 Converter and splitter | Sonnet for HTML or simple text; Opus for a TeX source full of DP macros like *Probability*'s | Sonnet writes ordinary conversion code well; a 1,500-line converter with macro rewriting and AST post-processing is where a stronger model pays for itself |
| 4 Bulk mechanical edits (italics, footnote pairing) | Script, not a model | Models editing 150,000 words by hand will drift |
| 5 Anchors, linker, index | **Opus** to write the linkers; scripts to apply them | The *Probability* bug is exactly the kind a model introduces when it generalises a regex from a few examples; the strongest model is less likely to, not immune |
| 5 Page-break alignment from a scan | Script; Sonnet to resolve the places alignment fails | Short, local decisions with both texts shown |
| 6 Reading the linker review list | Sonnet is adequate; Haiku is risky | Each item is a small reading-comprehension question ("which chapter does this § mean?"), but there are hundreds and a wrong answer creates a confident wrong link |
| Rendering and fixing build errors | Sonnet | Routine |

In short: Sonnet can do most of the mechanical work in both guides, and should, once checked against a calibration sample. Haiku is plausible for clerical steps and for short, well-posed checks shown with their evidence, and should not do notation, tables, linker design or structural judgement. The cost difference between Sonnet and Opus is a factor of two on a bill that is small for one book. The step that most needs the strongest model is the one that looks easiest: writing the rule that turns "§ 4" into a link.
