#!/usr/bin/env python3
"""Estimate how much work it is to turn a Project Gutenberg text into a structured Quarto book.

Usage:  python3 -I pg_triage.py BOOK.txt [BOOK-h.htm]

Give the plain-text file, and the HTML file too if Gutenberg has one (it usually
carries more structure). Prints counts of the things that drive the effort:
headings and how regular they are, footnotes, internal cross-references, page
numbers, an index, tables, maths and illustrations. Then a tier, A (hours) to
D (treat as a scan project), with the reasons.

Standard library only. The counts are pattern matches, so they are estimates:
read the "examples" lines to see whether the patterns caught the right things.
"""

import re
import sys
from collections import Counter

ROMAN = r'[IVXLC]+'
NUMWORD = (r'(?:ONE|TWO|THREE|FOUR|FIVE|SIX|SEVEN|EIGHT|NINE|TEN|ELEVEN|TWELVE|'
           r'THIRTEEN|FOURTEEN|FIFTEEN|SIXTEEN|SEVENTEEN|EIGHTEEN|NINETEEN|TWENTY)')


def body_of(txt):
    """Text between the *** START and *** END lines, if present."""
    s = re.search(r'^\*\*\* ?START OF.*$', txt, re.M)
    e = re.search(r'^\*\*\* ?END OF.*$', txt, re.M)
    return txt[s.end() if s else 0: e.start() if e else len(txt)]


def show(label, n, examples, k=3):
    ex = '; '.join(e.strip()[:70] for e in examples[:k])
    print(f'  {label:<34} {n:>6}' + (f'   e.g. {ex}' if ex else ''))


def triage_txt(txt):
    body = body_of(txt)
    lines = body.split('\n')
    words = len(re.findall(r"\w+", body))
    r = {'words': words}

    # Source edition named?
    head = txt[:8000]
    r['edition'] = re.findall(r'(?im)^.*(?:transcribed from|produced from|this e-?text|edition of|'
                              r'published by|printed by|London:|New York:|Macmillan|Kegan Paul).*$', head)

    # Headings: lines with blank lines either side, short, matching a heading form.
    heads = []
    for i, ln in enumerate(lines):
        s = ln.strip()
        if not s or len(s) > 80:
            continue
        prev_blank = i == 0 or not lines[i - 1].strip()
        next_blank = i + 1 >= len(lines) or not lines[i + 1].strip()
        if not (prev_blank and next_blank or prev_blank and len(s) < 60):
            continue
        kind = None
        if re.match(rf'(?i)^(chapter|chap\.)\s+({ROMAN}|\d+|{NUMWORD})\b', s):
            kind = 'chapter'
        elif re.match(rf'(?i)^(part|book|volume|vol\.)\s+({ROMAN}|\d+|{NUMWORD})\b', s):
            kind = 'part'
        elif re.match(rf'(?i)^(essay|lecture|section|appendix|note)\b', s):
            kind = 'other-named'
        elif re.match(rf'^({ROMAN})\.?$', s) or re.match(r'^\d{1,3}\.$', s):
            kind = 'bare-number'
        elif re.match(r'^§\s*\d+', s):
            kind = 'section-sign'
        elif s.isupper() and len(s) > 3 and re.search('[A-Z]{3}', s):
            # a title line straight after a chapter/part line belongs to that heading
            kind = 'title-after-number' if heads and heads[-1][2] >= i - 3 and \
                heads[-1][0] in ('chapter', 'part', 'bare-number') else 'all-caps-line'
        if kind:
            heads.append((kind, s, i))
    r['heads'] = [(k, s) for k, s, _ in heads]

    # Numbered paragraphs / sections in running text, e.g. "3. The ..." at paragraph start.
    r['numbered_paras'] = re.findall(r'(?m)(?<=\n\n)\s*(?:§\s*)?\d{1,3}\.\s+[A-Z][^\n]{0,40}', body)

    # Footnotes.
    r['fn_refs'] = re.findall(r'(?<=\S)\[(?:\d{1,3}|[A-Z]|[*†‡])\]', body)  # not at line start
    r['fn_defs'] = re.findall(r'(?m)^\s*\[?(?:Footnote|FN|Note)\s*[\dA-Z*]+\s*:', body)
    r['fn_defs'] += re.findall(r'(?m)^\s*\[(?:\d{1,3}|[A-Z])\]\s+\S', body)

    # Internal cross-references.
    r['xref_page'] = re.findall(r'\b(?:p|pp|[Pp]age|[Pp]ages)\.?[^\S\n]+\d{1,4}(?:[^\S\n]*[-–][^\S\n]*\d{1,4})?\b', body)
    # mixed case only, so that 'CHAPTER IV' headings are not counted as references
    r['xref_chapter'] = re.findall(rf'\b(?:Chapter|chapter|Chap\.|chap\.|ch\.)[^\S\n]+(?:{ROMAN}|\d+)\b', body)
    r['xref_section'] = re.findall(r'§§?\s*\d+', body)
    r['xref_vague'] = re.findall(r'(?i)\b(?:see|cf\.|vide)\s+(?:above|below|supra|infra)\b', body)
    r['xref_numbered'] = re.findall(r'\b(?:[Pp]roposition|[Tt]heorem|[Ll]emma|[Dd]efinition|[Ee]quation|[Ff]ormula|'
                                    r'[Nn]ote|[Aa]ppendix|[Tt]able|[Ff]ig\.|[Ff]igure)[^\S\n]+\(?(?:\d+|[IVXLC]+\b)(?:\.\d+)?\)?', body)

    # Page numbers embedded in the text (some PG texts keep them).
    r['pagenums'] = re.findall(r'(?:(?<![\^_}\w])\{\d{1,4}\}|\[Pg\.? ?\d{1,4}\]|\[p\. ?\d{1,4}\]|\[Page \d{1,4}\])', body)

    # Index: a run of lines near the end that are mostly "Term, 12, 34".
    tail = lines[int(len(lines) * 0.75):]
    idx = [l for l in tail if re.search(r',\s*\d{1,4}(?:[-–]\d+)?(?:,\s*\d{1,4}(?:[-–]\d+)?)*\.?\s*$', l)]
    r['index_lines'] = idx

    # Tables, maths, illustrations, transcriber notes.
    r['table_lines'] = [l for l in lines if l.count('|') >= 2 or re.search(r'\S\s{4,}\S+\s{4,}\S', l)]
    r['math'] = re.findall(r'(?:\^[\w{(]|_\{|\\frac|\\sum|\[Formula|\[Equation|[∑∫√≤≥≠⊃∨∼∴∃∀ϕφψ])', body)
    r['illus'] = re.findall(r'(?i)\[Illustration[^\]]*\]', body)
    r['tn'] = re.findall(r'(?i)transcriber[’\']?s? note', txt)
    r['sic'] = re.findall(r'(?i)\[sic\]|\[\*\*', body)
    return r


def triage_html(h):
    r = {}
    r['h_tags'] = Counter(m.lower() for m in re.findall(r'<(h[1-6])\b', h, re.I))
    r['pagenum_spans'] = max(len(re.findall(r'class="pagenum"', h, re.I)),
                             len(re.findall(r'id="(?:Page_\w+|page_?\d+)"', h, re.I)))
    r['fn_anchors'] = len(re.findall(r'href="#(?:Footnote|FNanchor|fn)_?\w+', h, re.I))
    r['internal_links'] = len(re.findall(r'href="#(?!Footnote|FNanchor|fn)', h, re.I))
    r['page_links'] = len(re.findall(r'href="#Page_\w+', h, re.I))
    r['tables'] = len(re.findall(r'<table\b', h, re.I))
    r['images'] = len(re.findall(r'<img\b', h, re.I))
    r['mathml_svg'] = len(re.findall(r'<math\b|<svg\b|data-tex=|class="math', h, re.I))
    return r


def main():
    txt = open(sys.argv[1], encoding='utf-8', errors='replace').read()
    r = triage_txt(txt)
    hr = triage_html(open(sys.argv[2], encoding='utf-8', errors='replace').read()) if len(sys.argv) > 2 else None

    print(f'Words in body: {r["words"]:,}')
    print('Source edition named in the header:', 'yes' if r['edition'] else 'NO (find out before promising page numbers)')
    for e in r['edition'][:3]:
        print('   ', e.strip()[:100])

    kinds = Counter(k for k, _ in r['heads'])
    print('\nHeadings (plain text)')
    for k, n in kinds.most_common():
        show(k, n, [s for kk, s in r['heads'] if kk == k])
    show('numbered paragraphs (§-like)', len(r['numbered_paras']), r['numbered_paras'])

    print('\nNotes')
    show('footnote references [n]', len(r['fn_refs']), r['fn_refs'])
    show('footnote definitions', len(r['fn_defs']), r['fn_defs'])

    print('\nCross-references in the text')
    show('to pages (p. 123)', len(r['xref_page']), r['xref_page'])
    show('to chapters', len(r['xref_chapter']), r['xref_chapter'])
    show('to sections (§ 12)', len(r['xref_section']), r['xref_section'])
    show('to numbered items', len(r['xref_numbered']), r['xref_numbered'])
    show('vague (see above / below)', len(r['xref_vague']), r['xref_vague'])

    print('\nOther')
    show('page numbers kept in text', len(r['pagenums']), r['pagenums'])
    show('index-like lines (last quarter)', len(r['index_lines']), r['index_lines'])
    show('table-like lines', len(r['table_lines']), r['table_lines'])
    show('maths signals', len(r['math']), r['math'])
    show('illustrations', len(r['illus']), r['illus'])
    show("transcriber's notes mentioned", len(r['tn']), [])

    if hr:
        print('\nHTML version')
        print('  heading tags:', dict(hr['h_tags']) or 'none')
        for k in ('pagenum_spans', 'fn_anchors', 'internal_links', 'page_links', 'tables', 'images', 'mathml_svg'):
            print(f'  {k:<34} {hr[k]:>6}')

    # ---- Tier -------------------------------------------------------------
    reasons, score = [], 0
    has_pages = len(r['pagenums']) > 20 or (hr and hr['pagenum_spans'] > 20)
    page_refs = len(r['xref_page'])
    index_n = len(r['index_lines'])
    forms = Counter({k: n for k, n in kinds.items() if k != 'title-after-number'})
    regular = forms and forms.most_common(1)[0][1] >= 0.7 * sum(forms.values())
    if not r['edition']:
        score += 2; reasons.append('source edition unknown: page numbers and an index cannot be trusted to match any printing')
    if (page_refs > 30 or index_n > 100) and not has_pages:
        score += 3; reasons.append(f'{page_refs} page references and {index_n} index lines but no page numbers: '
                                   'linking them needs page positions from a scan of the right edition')
    elif page_refs > 30 or index_n > 100:
        score += 1; reasons.append('page references or an index to link, and page numbers exist to link them to')
    if not kinds:
        score += 2; reasons.append('no heading pattern found: structure must be found by reading')
    elif not regular:
        score += 1; reasons.append(f'headings come in {len(forms)} different forms: check each by eye')
    xrefs = len(r['xref_chapter']) + len(r['xref_section']) + len(r['xref_numbered'])
    if xrefs > 150:
        score += 2; reasons.append(f'{xrefs} chapter/section/item cross-references to link and verify')
    elif xrefs > 30:
        score += 1; reasons.append(f'{xrefs} chapter/section/item cross-references')
    if len(r['math']) > 200:
        score += 2; reasons.append(f'{len(r["math"])} maths signals: plain-text maths must be rebuilt as TeX, from a scan')
    elif len(r['math']) > 20:
        score += 1; reasons.append('some maths to rebuild')
    if len(r['table_lines']) > 200:
        score += 1; reasons.append('many table-like lines: ASCII tables to rebuild')
    if len(r['fn_refs']) and abs(len(r['fn_refs']) - len(r['fn_defs'])) > 0.2 * len(r['fn_refs']):
        score += 1; reasons.append('footnote references and definitions do not pair up: inconsistent note format')
    if hr and hr['h_tags'] and hr['fn_anchors']:
        score -= 1; reasons.append('the HTML already marks headings and footnotes: start from it, not the text')

    tier = 'A' if score <= 1 else 'B' if score <= 3 else 'C' if score <= 6 else 'D'
    print(f'\nTier {tier} (score {score})')
    for x in reasons:
        print('  -', x)


if __name__ == '__main__':
    main()
