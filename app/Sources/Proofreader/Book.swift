import CryptoKit
import Foundation

// The text files cut into printed pages. A port of the Book class in
// scripts/review_server.py, and it must cut pages exactly as that does: the page
// fingerprints are compared with marks saved by either program.
//
// A page runs from its marker ([19]{#v1p19 .pagenum}) to the next one; a file's
// heading goes with its first page. A page's footnotes are the definitions whose
// references fall on it. Where a page break falls inside a pipe table, the whole
// table goes with the page that holds most of it, and the other page shows it
// greyed out ("context").
//
// All positions are UTF-16 offsets into an NSString.

private func rx(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
    try! NSRegularExpression(pattern: p, options: o)
}

let MARK = rx(#"\[([^\]\s]+)\]\{#([A-Za-z0-9_.:-]+) \.pagenum\}"#)
let DEF = rx(#"^\[\^([^\]\s]+)\]:"#, [.anchorsMatchLines])
private let FENCE = rx(#"^(:{3,})\s*(.*?)\s*$"#)
private let LIST_PREFIX = rx(#"^[ \t]*(?:[-*+]|\d+[.)])?[ \t]*$"#)
private let FRONT_MATTER = rx(#"\A---\n.*?\n---\n"#, [.dotMatchesLineSeparators])
private let HEADING = rx(#"^#\s+(.+?)\s*(?:\{[^}]*\})?\s*$"#, [.anchorsMatchLines])
private let CHAPTER_FILE = rx(#"ch(\d\d)\.qmd$"#)

struct PageContext {
    let start: Int
    let end: Int
    let owner: String
    let pos: String   // "before" or "after" this page's own text
}

final class Page {
    let key: String       // the marker id, e.g. v1p19
    let label: String     // the printed page number, e.g. 19
    let volume: String
    let file: String
    var chapter: String
    let start: Int
    let end: Int
    var notes: [(Int, Int)] = []
    var context: PageContext?
    var hash = ""
    var prev: String?
    var next: String?

    init(key: String, label: String, volume: String, file: String, chapter: String, start: Int, end: Int) {
        self.key = key; self.label = label; self.volume = volume; self.file = file
        self.chapter = chapter; self.start = start; self.end = end
    }
}

extension NSString {
    func sub(_ a: Int, _ b: Int) -> String {
        let a = max(0, min(a, length)), b = max(a, min(b, length))
        return substring(with: NSRange(location: a, length: b - a))
    }
    func charIs(_ i: Int, _ c: unichar) -> Bool { i >= 0 && i < length && character(at: i) == c }
    /// Python's s.rfind(c, 0, end)
    func rfind(_ c: unichar, before end: Int) -> Int {
        var i = min(end, length) - 1
        while i >= 0 { if character(at: i) == c { return i }; i -= 1 }
        return -1
    }
    /// Python's s.find(c, start)
    func find(_ c: unichar, from start: Int) -> Int {
        var i = max(0, start)
        while i < length { if character(at: i) == c { return i }; i += 1 }
        return -1
    }
    func count(_ c: unichar, _ a: Int, _ b: Int) -> Int {
        var n = 0, i = max(0, a)
        let e = min(b, length)
        while i < e { if character(at: i) == c { n += 1 }; i += 1 }
        return n
    }
}

private let NL: unichar = 10       // \n
private let PIPE: unichar = 124    // |

func bodyStart(_ s: NSString) -> Int {
    FRONT_MATTER.firstMatch(in: s as String, range: NSRange(location: 0, length: s.length))
        .map { $0.range.location + $0.range.length } ?? 0
}

/// Fenced divs (:::) still open at the end of `text`.
func divStack(_ text: String, _ stack: [String] = []) -> [String] {
    var stack = stack
    for line in text.components(separatedBy: "\n") {
        let ns = line as NSString
        guard let m = FENCE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
        let attrs = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
        if !attrs.isEmpty {
            stack.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if !stack.isEmpty {
            stack.removeLast()
        }
    }
    return stack
}

/// Start and end of the pipe table containing the line that starts at `a`.
private func tableExtent(_ s: NSString, _ a: Int) -> (Int, Int) {
    var ta = a
    while ta > 0 {
        let prev = s.rfind(NL, before: ta - 1) + 1
        if !s.charIs(prev, PIPE) { break }
        ta = prev
    }
    var tb = a
    while tb < s.length && s.charIs(tb, PIPE) {
        let nl = s.find(NL, from: tb)
        tb = nl < 0 ? s.length : nl + 1
    }
    return (ta, tb)
}

private func chapterLabel(_ rel: String, _ s: NSString, _ a: Int, _ b: Int) -> String {
    let body = s.sub(a, b)
    let nb = body as NSString
    var title = (rel as NSString).lastPathComponent
    if let m = HEADING.firstMatch(in: body, range: NSRange(location: 0, length: nb.length)) {
        title = nb.substring(with: m.range(at: 1))
    }
    if let n = CHAPTER_FILE.firstMatch(in: rel, range: NSRange(location: 0, length: (rel as NSString).length)),
       let num = Int((rel as NSString).substring(with: n.range(at: 1))) {
        return "Ch. \(num). \(title)"
    }
    return title
}

// Page files (docs/formats.md, "Page files"): each file is one page. Its key is
// the file name without its extension; its label is the `page:` line of the
// header, the part before the first "\n---\n".
private let PAGE_LINE = rx(#"^page:[ \t]*(\S+)[ \t]*$"#, [.anchorsMatchLines])

func pageFileLabel(_ s: NSString) -> String? {
    let sep = s.range(of: "\n---\n")
    guard sep.location != NSNotFound else { return nil }
    let head = s.substring(to: sep.location)
    let nh = head as NSString
    guard let m = PAGE_LINE.firstMatch(in: head, range: NSRange(location: 0, length: nh.length)) else { return nil }
    return nh.substring(with: m.range(at: 1))
}

func fingerprint(_ source: String, _ notes: String) -> String {
    let d = Insecure.SHA1.hash(data: Data((source + "\n\0\n" + notes).utf8))
    return String(d.map { String(format: "%02x", $0) }.joined().prefix(12))
}

final class Book {
    let project: Project
    private(set) var pages: [Page] = []
    private(set) var byKey: [String: Page] = [:]
    private(set) var texts: [String: NSString] = [:]
    private(set) var warnings: [String] = []
    /// Goes up each time the text is re-read, so the app knows to refresh.
    private(set) var version = 0
    private var signature: [String] = []

    init(project: Project) { self.project = project }

    /// Re-read the text files if any has changed since last time.
    func refresh() {
        let fm = FileManager.default
        let sig = project.textFiles.map { rel -> String in
            let attrs = try? fm.attributesOfItem(atPath: project.textURL(rel).path)
            let t = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            let n = (attrs?[.size] as? Int) ?? -1
            return "\(rel)|\(t)|\(n)"
        }
        if sig != signature {
            build()
            signature = sig
            version += 1
        }
    }

    private func build() {
        var pages: [Page] = [], texts: [String: NSString] = [:], warnings: [String] = []
        for rel in project.textFiles {
            guard var str = try? String(contentsOf: project.textURL(rel), encoding: .utf8) else {
                warnings.append("Couldn't read \(rel).")
                continue
            }
            if str.contains("\r") { str = str.replacingOccurrences(of: "\r\n", with: "\n") }
            let s = str as NSString
            texts[rel] = s
            if project.isPageFiles {
                // the whole file is the page, with no notes and no context
                let key = ((rel as NSString).lastPathComponent as NSString).deletingPathExtension
                let label = pageFileLabel(s)
                if label == nil { warnings.append("\(rel): no 'page:' line in the header.") }
                pages.append(Page(key: key, label: label ?? key, volume: project.volumeId(of: key),
                                  file: rel, chapter: "", start: 0, end: s.length))
                continue
            }
            let whole = s.length
            let bStart = bodyStart(s)
            let firstDef = DEF.firstMatch(in: str, options: [.withoutAnchoringBounds],
                                          range: NSRange(location: bStart, length: whole - bStart))
            let bEnd = firstDef?.range.location ?? whole
            let chapter = chapterLabel(rel, s, bStart, bEnd)

            struct Cut { var cut: Int; let key: String; let label: String; let context: (Int, Int, String)? }
            var cuts: [Cut] = []
            for mk in MARK.matches(in: str, options: [.withoutAnchoringBounds],
                                   range: NSRange(location: bStart, length: bEnd - bStart)) {
                let label = s.substring(with: mk.range(at: 1)), key = s.substring(with: mk.range(at: 2))
                let pos = mk.range.location
                let a = s.rfind(NL, before: pos) + 1
                var context: (Int, Int, String)?
                var cut: Int
                if s.charIs(a, PIPE) {
                    // page break inside a table: the table goes with the page holding most of its rows
                    let (ta, tb) = tableExtent(s, a)
                    let afterRows = s.count(NL, a, tb), beforeRows = s.count(NL, ta, a)
                    cut = afterRows >= beforeRows ? ta : tb
                    context = (ta, tb, cut == ta ? "start" : "end")
                } else if LIST_PREFIX.firstMatch(in: s.sub(a, pos), range: NSRange(location: 0, length: pos - a)) != nil {
                    cut = a
                } else {
                    cut = pos
                }
                if let last = cuts.last, cut < last.cut { cut = pos }
                cuts.append(Cut(cut: cut, key: key, label: label, context: context))
            }

            var filePages: [Page] = []
            for (i, c) in cuts.enumerated() {
                let start = i == 0 ? bStart : c.cut
                let end = i + 1 < cuts.count ? cuts[i + 1].cut : bEnd
                filePages.append(Page(key: c.key, label: c.label, volume: project.volumeId(of: c.key),
                                      file: rel, chapter: chapter, start: start, end: end))
            }
            // a table split across a page break is shown on the other page too
            for (i, c) in cuts.enumerated() where i > 0 {
                guard let (ta, tb, whereTo) = c.context else { continue }
                if whereTo == "start" {
                    filePages[i - 1].context = PageContext(start: ta, end: tb, owner: filePages[i].key, pos: "after")
                } else {
                    filePages[i].context = PageContext(start: ta, end: tb, owner: filePages[i - 1].key, pos: "before")
                }
            }

            // footnote definitions go with the page that references them
            let defs = DEF.matches(in: str, options: [.withoutAnchoringBounds],
                                   range: NSRange(location: bEnd, length: whole - bEnd))
            for (j, d) in defs.enumerated() {
                let a = d.range.location
                let b = j + 1 < defs.count ? defs[j + 1].range.location : whole
                let label = s.substring(with: d.range(at: 1))
                let ref = "[^" + label + "]"
                var home = filePages.first { p in
                    s.range(of: ref, options: [.literal], range: NSRange(location: p.start, length: p.end - p.start)).location != NSNotFound
                }
                if home == nil {
                    // labels like v1p230n2 name their page
                    home = filePages.first { label.hasPrefix($0.key + "n") }
                    warnings.append("\(rel): footnote \(label) has no reference; shown on \(home?.key ?? "no page").")
                }
                home?.notes.append((a, b))
            }
            pages.append(contentsOf: filePages)
        }

        if project.isPageFiles {
            // page files have no chapters; group them in twenties for the overview
            for i in stride(from: 0, to: pages.count, by: 20) {
                let group = pages[i..<min(i + 20, pages.count)]
                let label = "pp. \(group.first!.label)–\(group.last!.label)"
                for p in group { p.chapter = label }
            }
        }

        var byKey: [String: Page] = [:]
        for p in pages {
            if byKey[p.key] != nil { warnings.append("Page marker \(p.key) appears twice (\(p.file)).") }
            byKey[p.key] = p
            let s = texts[p.file]!
            p.hash = fingerprint(source(of: p, s), notes(of: p, s))
            if project.location(of: p.key) == nil {
                warnings.append("Page \(p.key) (\(p.file)) has no scan in the project's page map.")
            }
        }
        for (i, p) in pages.enumerated() {
            p.prev = i > 0 ? pages[i - 1].key : nil
            p.next = i + 1 < pages.count ? pages[i + 1].key : nil
        }
        self.pages = pages; self.byKey = byKey; self.texts = texts; self.warnings = warnings
    }

    func source(of p: Page, _ s: NSString) -> String { s.sub(p.start, p.end) }

    func notes(of p: Page, _ s: NSString) -> String {
        let parts = p.notes.map { (a, b) -> String in
            var t = s.sub(a, b)
            while t.hasSuffix("\n") { t.removeLast() }
            return t + "\n"
        }
        return parts.joined(separator: "\n").trimmingNewlines()
    }

    /// The page as standalone Markdown for pandoc: reopen any divs the page
    /// starts inside, close any it leaves open, and add its footnotes.
    func renderMarkdown(_ p: Page, _ s: NSString, source: String, notes: String) -> String {
        let opened = divStack(s.sub(bodyStart(s), p.start))
        let leftOpen = divStack(source, opened)
        var md = ""
        if !opened.isEmpty { md += opened.joined(separator: "\n\n") + "\n\n" }
        md += source
        md += "\n\n" + leftOpen.map { _ in ":::" }.joined(separator: "\n\n")
        if !notes.isEmpty { md += "\n\n" + notes }
        return md + "\n"
    }
}

extension String {
    /// Python's str.strip("\n")
    func trimmingNewlines() -> String {
        var s = Substring(self)
        while s.hasPrefix("\n") { s.removeFirst() }
        while s.hasSuffix("\n") { s.removeLast() }
        return String(s)
    }
}
