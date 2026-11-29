import Foundation

/// The file name used for a proofreader's reviews. scripts/make_proofproject.py
/// uses the same rule.
func reviewerSlug(_ name: String) -> String {
    var out = "", dash = false
    for ch in name.lowercased().unicodeScalars {
        if CharacterSet.letters.contains(ch) || CharacterSet.decimalDigits.contains(ch) {
            if dash && !out.isEmpty { out += "-" }
            out.unicodeScalars.append(ch)
            dash = false
        } else {
            dash = true
        }
    }
    return out.isEmpty ? "reviewer" : out
}

private func now() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    f.timeZone = .current
    return f.string(from: Date())
}

/// An open project, as one proofreader sees it. Each proofreader's marks and
/// suggestions are kept in their own file, reviews/<name>.json, so several
/// people can share a project folder (in Dropbox, say) without overwriting each
/// other's work. The app never changes the text files.
///
/// Not thread-safe: the web bridge calls it from one serial queue.
final class Session {
    let project: Project
    let book: Book
    let renderer: Renderer
    let scans = ScanRenderer()
    let reviewer: String

    init(project: Project, reviewer: String, renderer: Renderer) {
        self.project = project
        self.reviewer = reviewer
        self.renderer = renderer
        book = Book(project: project)
        book.refresh()
    }

    var reviewFile: URL { project.reviewsDir.appendingPathComponent(reviewerSlug(reviewer) + ".json") }

    // ------------------------------------------------------------ reviews

    func loadState() -> [String: Any] {
        if let d = try? Data(contentsOf: reviewFile),
           var j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            if j["pages"] == nil { j["pages"] = [String: Any]() }
            if j["suggestions"] == nil { j["suggestions"] = [Any]() }
            return j
        }
        return ["format": "proofreader-review", "version": 1, "reviewer": reviewer,
                "pages": [String: Any](), "suggestions": [Any]()]
    }

    func saveState(_ st: [String: Any]) throws {
        var st = st
        st["reviewer"] = reviewer
        try FileManager.default.createDirectory(at: project.reviewsDir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: st,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (data + Data("\n".utf8)).write(to: reviewFile, options: .atomic)
    }

    /// Everyone else's review files.
    func others() -> [[String: Any]] {
        let mine = reviewFile.standardizedFileURL.path
        let files = (try? FileManager.default.contentsOfDirectory(at: project.reviewsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && $0.standardizedFileURL.path != mine }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url -> [String: Any]? in
                guard let d = try? Data(contentsOf: url),
                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
                return ["reviewer": j["reviewer"] as? String ?? url.deletingPathExtension().lastPathComponent,
                        "pages": j["pages"] ?? [String: Any](), "suggestions": j["suggestions"] ?? [Any]()]
            }
    }

    // ------------------------------------------------------------ requests from the page

    func projectInfo() -> [String: Any] {
        book.refresh()
        return [
            "title": project.title, "author": project.author, "reviewer": reviewer,
            "reviewFile": reviewFile.path, "textFormat": project.textFormat,
            "hasGuide": project.guideURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
            "volumes": project.volumes.map { ["id": $0.id, "label": $0.label] },
            "version": book.version,
            "warnings": book.warnings,
            "pages": book.pages.map { ["key": $0.key, "label": $0.label, "volume": $0.volume,
                                       "file": $0.file, "chapter": $0.chapter, "hash": $0.hash] },
            "state": loadState(), "others": others(),
        ]
    }

    func states() -> [String: Any] { ["state": loadState(), "others": others()] }

    func page(_ key: String) throws -> [String: Any] {
        book.refresh()
        guard let p = book.byKey[key], let s = book.texts[p.file] else { throw ProofError("There's no page \(key).") }
        let source = book.source(of: p, s), notes = book.notes(of: p, s)
        var ctx: Any = NSNull()
        if let c = p.context, let owner = book.byKey[c.owner] {
            ctx = ["html": renderer.html(s.sub(c.start, c.end)), "owner": owner.key,
                   "owner_label": owner.label, "pos": c.pos]
        }
        let html = project.isPageFiles
            ? renderedPage(p, source: source)
            : renderer.html(book.renderMarkdown(p, s, source: source, notes: notes))
        return [
            "key": p.key, "label": p.label, "volume": p.volume, "file": p.file, "chapter": p.chapter,
            "hash": p.hash, "pdfPage": project.location(of: key)?.pdfPage ?? NSNull(),
            "source": source, "notes": notes,
            "html": html,
            "context": ctx, "prev": p.prev ?? NSNull(), "next": p.next ?? NSNull(),
            "version": book.version,
        ]
    }

    /// For page files: the page's ready-made HTML, written by the book's own
    /// renderer when the project folder was made. The app can't render page
    /// files itself, so a missing page is shown as plain text.
    private func renderedPage(_ p: Page, source: String) -> String {
        if let html = try? String(contentsOf: project.renderedURL(p.file), encoding: .utf8) { return html }
        return "<p class=\"render-note\">This page hasn't been rendered, so it's shown as text. "
            + "The editor can render it by refreshing the project folder.</p>"
            + "<pre class=\"render-preview\">\(escapeHTML(source))</pre>"
    }

    func preview(_ key: String, source: String, notes: String) throws -> [String: Any] {
        guard let p = book.byKey[key], let s = book.texts[p.file] else { throw ProofError("There's no page \(key).") }
        if project.isPageFiles {
            // the book's renderer is a Python program the app doesn't carry
            return ["html": "<p class=\"render-note\">Shown as text. The page will be rendered after the editor applies the change.</p>"
                + "<pre class=\"render-preview\">\(escapeHTML(source))</pre>"]
        }
        return ["html": renderer.html(book.renderMarkdown(p, s, source: source, notes: notes.trimmingNewlines()))]
    }

    func mark(_ key: String, correct: Bool) throws -> [String: Any] {
        book.refresh()
        guard let p = book.byKey[key] else { throw ProofError("There's no page \(key).") }
        var st = loadState()
        var pages = st["pages"] as? [String: Any] ?? [:]
        if correct {
            pages[key] = ["status": "correct", "hash": p.hash, "at": now()]
        } else {
            pages.removeValue(forKey: key)
        }
        st["pages"] = pages
        try saveState(st)
        return states()
    }

    func suggest(_ key: String, comment: String, source: String?, notes: String?) throws -> [String: Any] {
        book.refresh()
        guard let p = book.byKey[key], let s = book.texts[p.file] else { throw ProofError("There's no page \(key).") }
        let origSource = book.source(of: p, s), origNotes = book.notes(of: p, s)
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSource = source ?? origSource
        let newNotes = (notes ?? origNotes).trimmingNewlines()
        let textChanged = newSource != origSource, notesChanged = newNotes != origNotes
        if comment.isEmpty && !textChanged && !notesChanged {
            throw ProofError("Nothing to save: add a comment or change the text.")
        }
        var sug: [String: Any] = [
            "id": String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8)),
            "key": p.key, "label": p.label, "file": p.file, "status": "open", "at": now(),
            "comment": comment, "hash": p.hash,
        ]
        if textChanged { sug["original"] = origSource; sug["proposed"] = newSource }
        if notesChanged { sug["original_notes"] = origNotes; sug["proposed_notes"] = newNotes }
        var st = loadState()
        var list = st["suggestions"] as? [Any] ?? []
        list.append(sug)
        st["suggestions"] = list
        try saveState(st)
        return states()
    }

    func withdraw(_ id: String) throws -> [String: Any] {
        var st = loadState()
        let list = st["suggestions"] as? [[String: Any]] ?? []
        st["suggestions"] = list.filter { !($0["id"] as? String == id && $0["status"] as? String == "open") }
        try saveState(st)
        return states()
    }

    func guideHTML() -> [String: Any] {
        guard let url = project.guideURL, let md = try? String(contentsOf: url, encoding: .utf8) else {
            return ["html": "<p>This project has no guide.</p>"]
        }
        return ["html": renderer.html(md)]
    }
}
