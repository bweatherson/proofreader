import AppKit

// Testing aids, run from Terminal:
//   Proofreader --dump-pages PROJECT   each page as a JSON line (key, hash, Markdown)
//   Proofreader --scan PROJECT KEY OUT.png [--full]
let args = CommandLine.arguments
if args.count >= 3 && args[1] == "--dump-pages" {
    do {
        let project = try Project(url: URL(fileURLWithPath: args[2]))
        let book = Book(project: project)
        book.refresh()
        for w in book.warnings { FileHandle.standardError.write(Data("warning: \(w)\n".utf8)) }
        for p in book.pages {
            let s = book.texts[p.file]!
            let source = book.source(of: p, s), notes = book.notes(of: p, s)
            var o: [String: Any] = ["key": p.key, "label": p.label, "volume": p.volume, "file": p.file,
                                    "chapter": p.chapter, "hash": p.hash,
                                    "md": book.renderMarkdown(p, s, source: source, notes: notes),
                                    "prev": p.prev ?? NSNull(), "next": p.next ?? NSNull()]
            if let c = p.context { o["context"] = ["text": s.sub(c.start, c.end), "owner": c.owner, "pos": c.pos] }
            let d = try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
            print(String(data: d, encoding: .utf8)!)
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
if args.count >= 5 && args[1] == "--scan" {
    do {
        let project = try Project(url: URL(fileURLWithPath: args[2]))
        let data = try ScanRenderer().png(project: project, key: args[3], full: args.contains("--full"))
        try data.write(to: URL(fileURLWithPath: args[4]))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
