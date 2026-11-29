"""Cut a Quarto book's chapter files into printed pages, exactly as the
Proofreader app does (app/Sources/Proofreader/Book.swift in treatise-on-money).

The page fingerprints computed here must equal the app's, because the app saves
each mark and suggestion with the fingerprint of the page it was made on, and
apply_reviews.py uses it to tell whether the text has changed since.

A page runs from its marker ([19]{#v1p19 .pagenum}) to the next one; a file's
heading goes with its first page. A page's footnotes are the definitions whose
references fall on it. Where a page break falls inside a pipe table, the whole
table goes with the page that holds most of its rows.

Two text formats are supported, named by the project file's "textFormat":

- "quarto" (the default): Markdown chapter files cut at their page markers.
- "page-files": one file per printed page (the Ramsey edition's pages/pNNN.txt).
  The page's key is the file name without its extension; its label is the
  `page:` line of the header (the lines before the first `---` line), or the
  key if there is none. The whole file is the page's source; it has no notes.

Standard library only.
"""

import hashlib
import os
import re

MARK = re.compile(r"\[([^\]\s]+)\]\{#([A-Za-z0-9_.:-]+) \.pagenum\}")
DEF = re.compile(r"^\[\^([^\]\s]+)\]:", re.M)
FENCE = re.compile(r"^(:{3,})\s*(.*?)\s*$")
LIST_PREFIX = re.compile(r"[ \t]*(?:[-*+]|\d+[.)])?[ \t]*")
FRONT_MATTER = re.compile(r"---\n.*?\n---\n", re.S)
HEADING = re.compile(r"^#\s+(.+?)\s*(?:\{[^}]*\})?\s*$", re.M)
CHAPTER_FILE = re.compile(r"ch(\d\d)\.qmd$")


def fingerprint(source, notes):
    return hashlib.sha1((source + "\n\0\n" + notes).encode("utf-8")).hexdigest()[:12]


def body_start(s):
    m = FRONT_MATTER.match(s)
    return m.end() if m else 0


def body_end(s):
    d = DEF.search(s, body_start(s))
    return d.start() if d else len(s)


def table_extent(s, a):
    """Start and end of the pipe table containing the line that starts at a."""
    ta = a
    while ta > 0:
        prev = s.rfind("\n", 0, ta - 1) + 1
        if s[prev:prev + 1] != "|":
            break
        ta = prev
    tb = a
    while tb < len(s) and s[tb:tb + 1] == "|":
        nl = s.find("\n", tb)
        tb = len(s) if nl < 0 else nl + 1
    return ta, tb


def chapter_label(rel, s, a, b):
    m = HEADING.search(s[a:b])
    title = m.group(1) if m else os.path.basename(rel)
    n = CHAPTER_FILE.search(rel)
    return f"Ch. {int(n.group(1))}. {title}" if n else title


class Page:
    __slots__ = ("key", "label", "file", "chapter", "start", "end", "notes", "hash", "index")

    def __init__(self, key, label, file, chapter, start, end):
        self.key, self.label, self.file, self.chapter = key, label, file, chapter
        self.start, self.end = start, end
        self.notes = []      # (start, end) of each footnote definition
        self.hash = ""
        self.index = 0

    def source(self, s):
        return s[self.start:self.end]

    def notes_text(self, s):
        return "\n".join(s[a:b].rstrip("\n") + "\n" for a, b in self.notes).strip("\n")


def cut_file(rel, s):
    """The pages of one chapter file, and any warnings."""
    warnings = []
    bs, be = body_start(s), body_end(s)
    chapter = chapter_label(rel, s, bs, be)
    cuts = []
    for mk in MARK.finditer(s, bs, be):
        label, key, pos = mk.group(1), mk.group(2), mk.start()
        a = s.rfind("\n", 0, pos) + 1
        if s[a:a + 1] == "|":
            ta, tb = table_extent(s, a)
            after_rows, before_rows = s.count("\n", a, tb), s.count("\n", ta, a)
            cut = ta if after_rows >= before_rows else tb
        elif LIST_PREFIX.fullmatch(s[a:pos]):
            cut = a
        else:
            cut = pos
        if cuts and cut < cuts[-1][0]:
            cut = pos
        cuts.append((cut, key, label))
    pages = []
    for i, (cut, key, label) in enumerate(cuts):
        start = bs if i == 0 else cut
        end = cuts[i + 1][0] if i + 1 < len(cuts) else be
        pages.append(Page(key, label, rel, chapter, start, end))

    starts = [m.start() for m in DEF.finditer(s, be)]
    for j, a in enumerate(starts):
        b = starts[j + 1] if j + 1 < len(starts) else len(s)
        label = DEF.match(s, a).group(1)
        ref = "[^" + label + "]"
        home = next((p for p in pages if s.find(ref, p.start, p.end) >= 0), None)
        if home is None:
            home = next((p for p in pages if label.startswith(p.key + "n")), None)
            warnings.append(f"{rel}: footnote {label} has no reference; "
                            f"shown on {home.key if home else 'no page'}")
        if home:
            home.notes.append((a, b))
    for p in pages:
        p.hash = fingerprint(p.source(s), p.notes_text(s))
    return pages, warnings


PAGE_LINE = re.compile(r"^page:[ \t]*(\S+)[ \t]*$", re.M)


def page_file_label(s):
    """The `page:` value in a page file's header, or None."""
    head = s.split("\n---\n", 1)[0] if "\n---\n" in s else ""
    m = PAGE_LINE.search(head)
    return m.group(1) if m else None


def cut_page_file(rel, s):
    """A page file is one page: the whole file, with no notes."""
    key = os.path.splitext(os.path.basename(rel))[0]
    label = page_file_label(s)
    warnings = [] if label else [f"{rel}: no 'page:' line in the header"]
    p = Page(key, label or key, rel, "", 0, len(s))
    p.hash = fingerprint(s, "")
    return [p], warnings


def cut(rel, s, fmt="quarto"):
    return cut_page_file(rel, s) if fmt == "page-files" else cut_file(rel, s)


class Book:
    """All the text files of a book, cut into pages."""

    def __init__(self, root, files, fmt="quarto", texts=None):
        self.root, self.files, self.format = root, list(files), fmt
        self.texts, self.pages, self.by_key, self.warnings = {}, [], {}, []
        for rel in self.files:
            if texts is not None and rel in texts:
                s = texts[rel]
            else:
                with open(os.path.join(root, rel), encoding="utf-8", newline="") as f:
                    s = f.read().replace("\r\n", "\n")
            self.texts[rel] = s
            pages, w = cut(rel, s, fmt)
            self.pages.extend(pages)
            self.warnings.extend(w)
        for i, p in enumerate(self.pages):
            p.index = i
            if p.key in self.by_key:
                self.warnings.append(f"Page marker {p.key} appears twice ({p.file}).")
            self.by_key[p.key] = p


def quarto_chapters(root, quarto="_quarto.yml", pattern=None, exclude=()):
    """The chapter files listed in _quarto.yml, in book order."""
    with open(os.path.join(root, quarto), encoding="utf-8") as f:
        y = f.read()
    files = re.findall(r"^\s*-\s+(?:file:\s*)?(\S+\.qmd)\s*$", y, re.M)
    if pattern:
        files = [f for f in files if re.fullmatch(pattern, f)]
    return [f for f in files if f not in set(exclude)]
