import CryptoKit
import Foundation

/// Markdown to HTML with pandoc. The app carries its own copy of pandoc
/// (Contents/Resources/bin/pandoc), so proofreaders needn't install anything.
final class Renderer {
    let pandoc: URL?
    private var cache: [String: String] = [:]
    private let lock = NSLock()

    init() {
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("bin/pandoc")) }
        for p in ["/usr/local/bin/pandoc", "/opt/homebrew/bin/pandoc",
                  "/Applications/quarto/bin/tools/aarch64/pandoc"] {
            candidates.append(URL(fileURLWithPath: p))
        }
        pandoc = candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func html(_ md: String) -> String {
        let key = Insecure.SHA1.hash(data: Data(md.utf8)).map { String(format: "%02x", $0) }.joined()
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        let out = run(md.replacingOccurrences(of: "```{mermaid}", with: "```mermaid"))
        lock.lock()
        if cache.count > 2000 { cache.removeAll() }
        cache[key] = out
        lock.unlock()
        return out
    }

    private func run(_ md: String) -> String {
        guard let pandoc else {
            return errorHTML("This copy of Proofreader is missing pandoc, which it needs to show the text.")
        }
        let p = Process()
        p.executableURL = pandoc
        p.arguments = ["-f", "markdown", "-t", "html", "--mathjax", "--wrap=none"]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = stderr
        do { try p.run() } catch {
            return errorHTML("Couldn't run pandoc: \(error.localizedDescription)")
        }
        let input = Data(md.utf8)
        DispatchQueue.global().async {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        var errData = Data()
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global().async { errData = stderr.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        g.wait()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            return errorHTML("pandoc failed:\n" + (String(data: errData, encoding: .utf8) ?? ""))
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }

    private func errorHTML(_ msg: String) -> String {
        "<pre class=\"render-error\">\(escapeHTML(msg))</pre>"
    }
}

func escapeHTML(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}
