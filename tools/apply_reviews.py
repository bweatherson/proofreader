"""Bring proofreaders' suggestions from the Proofreader app back into the book.

The app writes each proofreader's marks and suggestions to
PROJECT/reviews/<name>.json and never changes the text. This script reads all
of those files, compares each suggestion with the book's current text, and
applies the ones you accept to the book's own chapter files (not the copies in
PROJECT). What has been applied or rejected is kept in a ledger in the book
(the config's "ledger", by default review/applied.json), so the reviewers'
files are never written to.

    python3 -I apply_reviews.py CONFIG PROJECT status
    python3 -I apply_reviews.py CONFIG PROJECT list [--all]
    python3 -I apply_reviews.py CONFIG PROJECT show ID
    python3 -I apply_reviews.py CONFIG PROJECT apply ID [ID ...] [--write]
    python3 -I apply_reviews.py CONFIG PROJECT apply --clean [--write]
    python3 -I apply_reviews.py CONFIG PROJECT reject ID --reason "..."
    python3 -I apply_reviews.py CONFIG PROJECT done ID --note "fixed by hand"
    python3 -I apply_reviews.py CONFIG PROJECT provenance [--out FILE]

`apply` is a dry run unless --write is given: it prints what it would change.
An ID may be shortened to any unique prefix.

Each open suggestion is in one of these states:

  clean     the page is exactly as the proofreader saw it; safe to apply
  moved     the page has changed since, but each stretch the proofreader
            changed is still there, with its surrounding words, exactly once;
            the edit is rebased onto the current text (text edits only)
  stale     the passage has changed since; apply it by hand, then `done`
  already   the page already reads as proposed; mark it `done`
  comment   a comment with no edit; act on it by hand, then `done` or `reject`
  missing   the page marker no longer exists

Before writing, every change is re-cut into pages and refused if it would add,
remove or reorder a page marker (use --force only if that is the intent).
After applying, re-run proofproject.py so proofreaders see the new text.

Standard library only.
"""

import argparse
import datetime
import difflib
import getpass
import glob
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pages as P  # noqa: E402
import proofproject as PP  # noqa: E402


def now():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


# ---------------------------------------------------------------- reviews and ledger

def reviewer_slug(name):
    out, dash = "", False
    for ch in name.lower():
        if ch.isalnum():
            if dash and out:
                out += "-"
            out += ch
            dash = False
        else:
            dash = True
    return out or "reviewer"


def load_reviews(project):
    revs = []
    for path in sorted(glob.glob(os.path.join(project, "reviews", "*.json"))):
        with open(path, encoding="utf-8") as f:
            j = json.load(f)
        name = j.get("reviewer") or os.path.splitext(os.path.basename(path))[0]
        revs.append({"reviewer": name, "file": path, "pages": j.get("pages", {}),
                     "suggestions": j.get("suggestions", [])})
    return revs


class Ledger:
    def __init__(self, path):
        self.path = path
        self.data = {"format": "proofreader-applied", "version": 1, "entries": {}}
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                self.data = json.load(f)

    def get(self, uid):
        return self.data["entries"].get(uid)

    def record(self, uid, **entry):
        entry["at"] = now()
        self.data["entries"][uid] = entry

    def save(self):
        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        with open(self.path + ".tmp", "w", encoding="utf-8") as f:
            json.dump(self.data, f, indent=1, ensure_ascii=False, sort_keys=True)
            f.write("\n")
        os.replace(self.path + ".tmp", self.path)


# ---------------------------------------------------------------- matching

def parse_notes(text):
    """Footnote definitions in a page's notes, label -> text (no trailing newlines)."""
    out = {}
    ms = list(P.DEF.finditer(text))
    for i, m in enumerate(ms):
        b = ms[i + 1].start() if i + 1 < len(ms) else len(text)
        out[m.group(1)] = text[m.start():b].rstrip("\n")
    return out


def has_edit(sug):
    return "proposed" in sug or "proposed_notes" in sug


class Item:
    """One suggestion, with its state against the current text."""

    def __init__(self, rev, sug):
        self.rev, self.sug = rev, sug
        self.uid = reviewer_slug(rev["reviewer"]) + ":" + sug["id"]
        self.state = None
        self.span = None    # (start, end) of the passage to replace, for text edits
        self.patched = None  # for "moved": the page source with the edit rebased onto it

    @property
    def key(self):
        return self.sug["key"]


def classify(item, book):
    s = item.sug
    item.span = item.patched = None
    p = book.by_key.get(s["key"])
    if p is None:
        return "missing"
    if not has_edit(s):
        return "comment"
    text = book.texts[p.file]
    src, notes = p.source(text), p.notes_text(text)
    new_src = s.get("proposed", s.get("original", src))
    new_notes = s.get("proposed_notes", s.get("original_notes", notes))
    if p.hash == s.get("hash"):
        item.span = (p.start, p.end)
        return "clean"
    if src == new_src and notes == new_notes:
        return "already"
    if "proposed_notes" in s:
        return "stale"          # notes edits are applied only to an unchanged page
    patched = rebase(s.get("original", ""), s["proposed"], src)
    if patched is not None:
        item.span = (p.start, p.end)
        item.patched = patched
        return "moved"
    return "stale"


def hunks(old, new):
    """The changes from old to new, as (start, end, replacement) in old, word by word."""
    tok = lambda t: re.findall(r"\s+|\w+|[^\w\s]", t)
    ta, tb = tok(old), tok(new)
    pos, offs = 0, []
    for t in ta:
        offs.append(pos)
        pos += len(t)
    offs.append(pos)
    out = []
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, ta, tb, autojunk=False).get_opcodes():
        if op != "equal":
            out.append((offs[i1], offs[i2], "".join(tb[j1:j2])))
    return out


def rebase(old, new, cur):
    """Apply the old -> new edit to cur, which has changed elsewhere since.
    Each changed stretch must be found, with some of its surrounding text, exactly
    once in cur; otherwise None."""
    if not old:
        return None
    edits = []
    for a, b, rep in hunks(old, new):
        found = None
        # surrounding text: both sides first, then one side only (another
        # edit may sit just before or after this one); the probe must be
        # long enough to mean something and occur exactly once
        tries = [(n, n) for n in (40, 20, 10, 80, 160)] + \
                [(n, 0) for n in (40, 20, 10)] + [(0, n) for n in (40, 20, 10)]
        for nb, na in tries:
            pre, post = old[max(0, a - nb):a], old[b:b + na]
            probe = pre + old[a:b] + post
            if len(probe.strip()) < 12:
                continue
            if cur.count(probe) == 1:
                at = cur.index(probe) + len(pre)
                found = (at, at + (b - a), rep)
                break
        if found is None:
            return None
        edits.append(found)
    edits.sort()
    for x, y in zip(edits, edits[1:]):
        if x[1] > y[0]:
            return None
    for a, b, rep in reversed(edits):
        cur = cur[:a] + rep + cur[b:]
    return cur


# ---------------------------------------------------------------- applying

def apply_to_text(item, book):
    """The file's text with this suggestion applied."""
    s = item.sug
    p = book.by_key[s["key"]]
    text = book.texts[p.file]
    edits = []   # (start, end, replacement), applied from the end backwards
    if "proposed_notes" in s:
        old = parse_notes(s.get("original_notes", ""))
        new = parse_notes(s["proposed_notes"])
        spans = {}
        for a, b in p.notes:
            spans[P.DEF.match(text, a).group(1)] = (a, b)
        for label, body in new.items():
            if label in spans:
                a, b = spans[label]
                tail = text[a:b][len(text[a:b].rstrip("\n")):]
                if old.get(label) != body:
                    edits.append((a, b, body + tail))
        for label in old:
            if label not in new and label in spans:
                a, b = spans[label]
                edits.append((a, b, ""))
        added = [new[label] for label in new if label not in spans]
        if added:
            at = max((b for a, b in p.notes), default=len(text))
            before = text[:at]
            sep = "" if before.endswith("\n\n") else ("\n" if before.endswith("\n") else "\n\n")
            after = "" if at == len(text) else "\n"
            edits.append((at, at, sep + "\n\n".join(added) + "\n" + after))
    if "proposed" in s:
        a, b = item.span
        edits.append((a, b, item.patched if item.patched is not None else s["proposed"]))
    for a, b, rep in sorted(edits, key=lambda e: (e[0], e[1]), reverse=True):
        text = text[:a] + rep + text[b:]
    return p.file, text


def marker_check(rel, before, after):
    """Problems with page markers that a change would cause."""
    k0 = [m.group(2) for m in P.MARK.finditer(before)]
    k1 = [m.group(2) for m in P.MARK.finditer(after)]
    if k0 == k1:
        return None
    gone = [k for k in k0 if k not in k1]
    new = [k for k in k1 if k not in k0]
    bits = []
    if gone:
        bits.append("removes " + ", ".join(gone))
    if new:
        bits.append("adds " + ", ".join(new))
    if not bits:
        bits.append("reorders or duplicates markers")
    return f"{rel}: the change {'; '.join(bits)}"


def page_file_check(rel, before, after, renderer=None):
    """Problems a change to a page file would cause: a changed header (the page
    and scan lines), or, if the book has a renderer, a file it cannot read."""
    head = lambda t: t.split("\n---\n", 1)[0] if "\n---\n" in t else None
    if head(after) is None:
        return f"{rel}: the change removes the '---' line after the header"
    if head(before) != head(after):
        return f"{rel}: the change alters the header (page and scan lines)"
    if renderer is not None:
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".txt", encoding="utf-8", delete=False) as f:
            f.write(after)
        try:
            renderer.read_page(f.name)
        except Exception as e:
            return f"{rel}: the book's renderer rejects the changed page: {e}"
        finally:
            os.unlink(f.name)
    return None


def word_diff(a, b, context=8):
    """A compact inline diff: [-old-]{+new+}, with a few words either side."""
    tok = lambda t: re.findall(r"\s+|\w+|[^\w\s]", t)
    ta, tb = tok(a), tok(b)
    out = []
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, ta, tb, autojunk=False).get_opcodes():
        if op == "equal":
            seg = ta[i1:i2]
            if len(seg) > 2 * context:
                seg = seg[:context] + [" … "] + seg[-context:] if out else [" … "] + seg[-context:]
            out.append("".join(seg))
        else:
            if i2 > i1:
                out.append("[-" + "".join(ta[i1:i2]) + "-]")
            if j2 > j1:
                out.append("{+" + "".join(tb[j1:j2]) + "+}")
    text = "".join(out)
    # trim a long unchanged tail
    m = re.search(r"(?:\+\}|-\])([^\[\{]*)$", text)
    if m and len(m.group(1)) > 80:
        text = text[:m.start(1)] + m.group(1)[:60] + " …"
    return text.strip()


# ---------------------------------------------------------------- commands

def gather(c, project):
    files = PP.text_files(c)
    book = P.Book(c["_root"], files, PP.text_format(c))
    items = []
    for rev in load_reviews(project):
        for sug in rev["suggestions"]:
            if sug.get("status", "open") != "open":
                continue
            it = Item(rev, sug)
            it.state = classify(it, book)
            items.append(it)
    return files, book, items


def find_items(items, ids):
    out = []
    for i in ids:
        hits = [it for it in items if it.sug["id"].startswith(i) or it.uid.startswith(i)]
        if len(hits) != 1:
            sys.exit(f"{i}: {'no suggestion' if not hits else 'more than one suggestion'} matches.")
        out.append(hits[0])
    return out


def describe(it, book):
    p = book.by_key.get(it.key)
    where = f"p. {it.sug.get('label') or (p.label if p else '?')} ({it.key})"
    return (f"{it.sug['id']}  {it.state:<8} {where:<20} {it.rev['reviewer']}, "
            f"{it.sug.get('at', '')[:10]}: {it.sug.get('comment') or '(no comment)'}")


def cmd_status(c, a, book, items, ledger):
    revs = load_reviews(a.project)
    print(f"{len(book.pages)} pages in the book; {len(revs)} review file(s)")
    for r in revs:
        cur = sum(1 for k, v in r["pages"].items() if k in book.by_key and book.by_key[k].hash == v.get("hash"))
        print(f"  {r['reviewer']}: {len(r['pages'])} pages marked correct "
              f"({cur} still match the text), {len(r['suggestions'])} suggestions")
    pending = [it for it in items if not ledger.get(it.uid)]
    counts = {}
    for it in pending:
        counts[it.state] = counts.get(it.state, 0) + 1
    print(f"open suggestions not yet dealt with: {len(pending)}"
          + ("".join(f"; {n} {s}" for s, n in sorted(counts.items())) if counts else ""))


def cmd_list(c, a, book, items, ledger):
    shown = 0
    for it in sorted(items, key=lambda it: book.by_key[it.key].index if it.key in book.by_key else -1):
        done = ledger.get(it.uid)
        if done and not a.all:
            continue
        line = describe(it, book)
        if done:
            line += f"   [{done['status']}]"
        print(line)
        shown += 1
    if not shown:
        print("Nothing to do." if not a.all else "No suggestions.")


def cmd_show(c, a, book, items, ledger):
    for it in find_items(items, a.ids):
        print(describe(it, book))
        if ledger.get(it.uid):
            print("  ledger:", json.dumps(ledger.get(it.uid), ensure_ascii=False))
        s = it.sug
        if "proposed" in s:
            print("\n  text:  " + word_diff(s.get("original", ""), s["proposed"]))
        if "proposed_notes" in s:
            print("\n  notes: " + word_diff(s.get("original_notes", ""), s["proposed_notes"]))
        if it.state == "stale" and "original" in s and it.key in book.by_key:
            p = book.by_key[it.key]
            now_src = p.source(book.texts[p.file])
            print("\n  changed since the suggestion (then → now):  " + word_diff(s["original"], now_src))
        print()


def cmd_apply(c, a, book, items, ledger):
    if a.clean:
        todo = [it for it in items if it.state == "clean" and not ledger.get(it.uid)]
    else:
        todo = find_items(items, a.ids)
    if not todo:
        print("Nothing to apply.")
        return
    fmt = PP.text_format(c)
    renderer = PP.load_renderer(c) if fmt == "page-files" else None
    todo.sort(key=lambda it: (book.by_key[it.key].index if it.key in book.by_key else 0))
    files = list(book.files)
    texts = dict(book.texts)
    changed, applied = set(), 0
    for it in todo:
        if ledger.get(it.uid):
            print(f"{it.sug['id']}: already {ledger.get(it.uid)['status']}; skipped")
            continue
        # re-cut with the edits made so far in this run
        cur = P.Book(book.root, files, fmt, texts=texts)
        it.state = classify(it, cur)
        if it.state not in ("clean", "moved"):
            print(f"{it.sug['id']}: {it.state}; not applied (see `show {it.sug['id']}`)")
            continue
        p_before = cur.by_key[it.key]
        rel, new_text = apply_to_text(it, cur)
        problem = (page_file_check(rel, texts[rel], new_text, renderer) if fmt == "page-files"
                   else marker_check(rel, texts[rel], new_text))
        if problem and not a.force:
            print(f"{it.sug['id']}: refused: {problem} (use --force if that is intended)")
            continue
        texts[rel] = new_text
        changed.add(rel)
        applied += 1
        after = {p.key: p for p in P.cut(rel, new_text, fmt)[0]}
        hash_after = after[it.key].hash if it.key in after else None
        what = []
        if "proposed" in it.sug:
            what.append(word_diff(it.sug.get("original", ""), it.sug["proposed"]))
        if "proposed_notes" in it.sug:
            what.append("notes: " + word_diff(it.sug.get("original_notes", ""), it.sug["proposed_notes"]))
        print(f"{'applied' if a.write else 'would apply'} {it.sug['id']} ({it.state}) to {rel}, "
              f"p. {p_before.label}: {'  |  '.join(what)}")
        if a.write:
            ledger.record(it.uid, status="applied", how=it.state, reviewer=it.rev["reviewer"],
                          key=it.key, file=rel, by=a.by, hash_before=p_before.hash, hash_after=hash_after,
                          comment=it.sug.get("comment", ""))
    if a.write and changed:
        for rel in sorted(changed):
            path = os.path.join(book.root, rel)
            with open(path + ".tmp", "w", encoding="utf-8", newline="") as f:
                f.write(texts[rel])
            os.replace(path + ".tmp", path)
        ledger.save()
        print(f"wrote {len(changed)} file(s) and {os.path.relpath(ledger.path, book.root)}; "
              f"now re-run proofproject.py to refresh the proofreaders' copy")
    elif not a.write and applied:
        print(f"dry run: {applied} change(s) to {len(changed)} file(s); add --write to make them")


def cmd_close(c, a, book, items, ledger, status):
    for it in find_items(items, a.ids):
        note = a.reason if status == "rejected" else a.note
        ledger.record(it.uid, status=status, note=note or "", reviewer=it.rev["reviewer"],
                      key=it.key, by=a.by, comment=it.sug.get("comment", ""))
        print(f"{it.sug['id']}: {status}")
    ledger.save()


def cmd_provenance(c, a, book, items, ledger):
    revs = load_reviews(a.project)
    rows = ["key\tlabel\tfile\tstatus\tchecked_by\tstale_by\tlast_checked"]
    counts = {"checked": 0, "stale": 0, "unchecked": 0}
    for p in book.pages:
        ok, old, last = [], [], ""
        for r in revs:
            m = r["pages"].get(p.key)
            if not m or m.get("status") != "correct":
                continue
            if m.get("hash") == p.hash:
                ok.append(r["reviewer"])
                last = max(last, m.get("at", ""))
            else:
                old.append(r["reviewer"])
        st = "checked" if ok else ("stale" if old else "unchecked")
        counts[st] += 1
        rows.append("\t".join([p.key, p.label, p.file, st, "; ".join(ok), "; ".join(old), last]))
    out = "\n".join(rows) + "\n"
    if a.out:
        with open(a.out, "w", encoding="utf-8") as f:
            f.write(out)
        print(f"wrote {a.out}: {counts['checked']} checked, {counts['stale']} checked before "
              f"a later change, {counts['unchecked']} unchecked, of {len(book.pages)} pages")
    else:
        sys.stdout.write(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0],
                                 formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    ap.add_argument("config")
    ap.add_argument("project", help="the project folder that holds reviews/")
    ap.add_argument("--book", help="the book's folder, if not the one in CONFIG")
    ap.add_argument("--ledger", help="the ledger file, if not the one in CONFIG")
    ap.add_argument("--by", default=getpass.getuser(), help="who is applying (for the ledger)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    s = sub.add_parser("list")
    s.add_argument("--all", action="store_true", help="include those already dealt with")
    s = sub.add_parser("show")
    s.add_argument("ids", nargs="+")
    s = sub.add_parser("apply")
    s.add_argument("ids", nargs="*")
    s.add_argument("--clean", action="store_true", help="every suggestion in the clean state")
    s.add_argument("--write", action="store_true", help="make the changes (default: dry run)")
    s.add_argument("--force", action="store_true", help="allow changes to page markers")
    s = sub.add_parser("reject")
    s.add_argument("ids", nargs="+")
    s.add_argument("--reason", required=True)
    s = sub.add_parser("done")
    s.add_argument("ids", nargs="+")
    s.add_argument("--note", default="")
    s = sub.add_parser("provenance")
    s.add_argument("--out")
    a = ap.parse_args()
    if a.cmd == "apply" and not a.ids and not a.clean:
        ap.error("apply needs suggestion ids or --clean")

    c = PP.load_config(a.config, a.book)
    ledger = Ledger(a.ledger or os.path.join(c["_root"], c.get("ledger", "review/applied.json")))
    files, book, items = gather(c, a.project)
    for w in book.warnings:
        print("warning:", w, file=sys.stderr)
    {"status": cmd_status, "list": cmd_list, "show": cmd_show, "apply": cmd_apply,
     "provenance": cmd_provenance,
     "reject": lambda *x: cmd_close(*x, "rejected"),
     "done": lambda *x: cmd_close(*x, "done")}[a.cmd](c, a, book, items, ledger)


if __name__ == "__main__":
    main()
