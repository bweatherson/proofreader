"""A stand-in for a book's own renderer (Ramsey's is edition/tools/build.py)."""
import html

CSS = ".tr p{margin:.5em 0}\n"


def read_page(path):
    raw = open(path, encoding="utf-8").read()
    head, sep, body = raw.partition("\n---\n")
    if not sep:
        raise ValueError("no '---' line after the header")
    meta = dict(l.split(":", 1) for l in head.splitlines() if ":" in l)
    blocks, cur = [], None
    for ln in body.split("\n"):
        if ln.startswith("@"):
            if ln[1:].split()[0] not in ("p", "foot"):
                raise ValueError("unknown directive " + ln)
            cur = [ln, []]
            blocks.append(cur)
        elif ln.strip():
            if cur is None:
                raise ValueError("text before the first @directive")
            cur[1].append(ln)
    return {k.strip(): v.strip() for k, v in meta.items()}, blocks


def page_html(meta, blocks):
    return "".join("<p>%s</p>" % html.escape(" ".join(b[1])) for b in blocks)
