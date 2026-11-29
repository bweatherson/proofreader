"""Export a book as a project folder for the Proofreader app.

    python3 -I proofproject.py CONFIG DEST               # make or refresh DEST
    python3 -I proofproject.py CONFIG DEST --text-only   # refresh only the text
    python3 -I proofproject.py CONFIG --check            # report problems, write nothing

CONFIG is a small JSON file describing one book (see configs/ and README.md).
DEST then holds:

    <Title>.proofproject   the project file; double-click to open it
    scans/      the scan PDFs (copied when missing or changed)
    text/...    the chapter files, at the same paths as in the book
    styles.css  the book's stylesheet, if the config names one
    guide.md    the proofreaders' guide, if the config names one
    reviews/    one file per proofreader, written by the app and never touched here

Run it again after changing the text, so proofreaders see the current version.
Pages whose text changed show as "changed since checked" in the app.

Keep DEST private (a shared Dropbox folder is fine): it holds the scans.

This replaces treatise-on-money/scripts/make_proofproject.py for every book; for
the Treatise on Money it writes the same project file byte for byte.
Standard library only.
"""

import argparse
import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pages as P  # noqa: E402


# ---------------------------------------------------------------- config

def load_config(path, book=None):
    """Read CONFIG. Paths inside it are relative to the book's folder, except
    `pagemap` and `guide`, which may also be relative to the config file."""
    with open(path, encoding="utf-8") as f:
        c = json.load(f)
    c["_dir"] = os.path.dirname(os.path.abspath(path))
    root = book or c.get("book")
    if not root:
        sys.exit(f"{path}: no \"book\" folder given (or pass --book).")
    root = os.path.expanduser(root)
    if not os.path.isabs(root) and not book:
        root = os.path.join(c["_dir"], root)    # relative to the config file
    c["_root"] = os.path.abspath(root)
    for k in ("title", "volumes"):
        if k not in c:
            sys.exit(f"{path}: missing \"{k}\".")
    return c


def find(c, rel):
    """A path from the config: absolute, or under the book, or beside the config."""
    if rel is None:
        return None
    rel = os.path.expanduser(rel)
    if os.path.isabs(rel):
        return rel
    for base in (c["_root"], c["_dir"]):
        p = os.path.join(base, rel)
        if os.path.exists(p):
            return p
    return os.path.join(c["_root"], rel)


def text_files(c):
    t = c.get("text", {"quarto": "_quarto.yml"})
    if isinstance(t, list):
        return t
    return P.quarto_chapters(c["_root"], t.get("quarto", "_quarto.yml"),
                             t.get("pattern"), t.get("exclude", ()))


def page_map(c, book):
    """Each page marker's scan, for markers in the text: from the config's
    pagemap file where given, else left to the volumes' offset rules."""
    explicit = {}
    if c.get("pagemap"):
        with open(find(c, c["pagemap"]), encoding="utf-8") as f:
            explicit = json.load(f)
    out, missing = {}, []
    rules = [(v["markerPrefix"], v["id"]) for v in c["volumes"]
             if "markerPrefix" in v and "pdfOffset" in v]
    for p in book.pages:
        if p.key in explicit:
            out[p.key] = explicit[p.key]
        elif not any(p.key.startswith(pre) and p.key[len(pre):].isdigit() for pre, _ in rules):
            missing.append(p.key)
    return out, missing


# ---------------------------------------------------------------- copying

def copy_if_changed(src, dst):
    if os.path.exists(dst):
        with open(src, "rb") as a, open(dst, "rb") as b:
            if a.read() == b.read():
                return False
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copyfile(src, dst + ".tmp")
    os.replace(dst + ".tmp", dst)
    return True


def write_if_changed(path, text):
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            if f.read() == text:
                return False
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".tmp", path)
    return True


def project_json(c, files, pages):
    vols = []
    for v in c["volumes"]:
        d = {"id": v["id"], "label": v.get("label", ""), "scan": v["scan"]}
        for k in ("markerPrefix", "pdfOffset"):
            if k in v:
                d[k] = v[k]
        vols.append(d)
    project = {
        "format": "proofreader-project",
        "version": 1,
        "title": c["title"],
        "author": c.get("author", ""),
        "volumes": vols,
        "text": files,
        "pages": pages,
    }
    if c.get("styles"):
        project["styles"] = "styles.css"
    if c.get("guide"):
        project["guide"] = "guide.md"
    project["scanCrop"] = c.get("scanCrop", "largest-image")
    # Not read by the app yet; kept so the app can pick them up later.
    for k in ("mathjax",):
        if k in c:
            project[k] = c[k]
    return json.dumps(project, indent=1, ensure_ascii=False) + "\n"


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("config")
    ap.add_argument("dest", nargs="?")
    ap.add_argument("--book", help="the book's folder, if not the one in CONFIG")
    ap.add_argument("--text-only", action="store_true", help="refresh only the text files")
    ap.add_argument("--check", action="store_true", help="report problems and write nothing")
    a = ap.parse_args()
    c = load_config(a.config, a.book)
    root = c["_root"]

    files = text_files(c)
    book = P.Book(root, files)
    pages, missing = page_map(c, book)
    problems = list(book.warnings)
    if missing:
        problems.append(f"{len(missing)} page(s) have no scan location, e.g. {', '.join(missing[:5])}")
    for v in c["volumes"]:
        if not v.get("pdf") or not os.path.exists(find(c, v["pdf"])):
            problems.append(f"volume {v['id']}: scan PDF not found ({v.get('pdf')})")
    print(f"{c['title']}: {len(files)} text files, {len(book.pages)} pages")
    for w in problems:
        print("  warning:", w)
    if a.check:
        sys.exit(1 if problems else 0)
    if not a.dest:
        sys.exit("Give DEST, the project folder to make or refresh (or --check).")

    dest = os.path.abspath(os.path.expanduser(a.dest))
    if dest == root or any(dest.startswith(os.path.join(root, os.path.dirname(f)) + os.sep) or
                           dest == os.path.join(root, os.path.dirname(f)) for f in files if os.path.dirname(f)):
        sys.exit("Choose a folder outside the book's own text.")
    os.makedirs(os.path.join(dest, "reviews"), exist_ok=True)

    changed = sum(copy_if_changed(os.path.join(root, rel), os.path.join(dest, rel)) for rel in files)
    print(f"text: {changed} of {len(files)} files updated")

    if not a.text_only:
        for v in c["volumes"]:
            src = find(c, v.get("pdf"))
            dst = os.path.join(dest, v["scan"])
            if not src or not os.path.exists(src):
                continue
            if not os.path.exists(dst) or os.path.getsize(dst) != os.path.getsize(src):
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copyfile(src, dst)
                print(f"copied {v['scan']}")
        if c.get("styles"):
            copy_if_changed(find(c, c["styles"]), os.path.join(dest, "styles.css"))
        if c.get("guide"):
            g = find(c, c["guide"])
            if os.path.exists(g):
                copy_if_changed(g, os.path.join(dest, "guide.md"))
            else:
                print(f"  warning: guide {c['guide']} not found")

    name = c["title"] + ".proofproject"
    if write_if_changed(os.path.join(dest, name), project_json(c, files, pages)):
        print(f"wrote {name} ({len(pages)} pages in the page map)")


if __name__ == "__main__":
    main()
