import Foundation

struct ProofError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Volume {
    let id: String
    let label: String
    let scan: URL?
    /// Optional rule for pages missing from the project's page map: a marker id
    /// made of this prefix and an arabic page number n is on PDF page n + pdfOffset.
    let markerPrefix: String?
    let pdfOffset: Int?
}

struct PageLocation {
    let volume: String
    let pdfPage: Int   // 1-based, as PDF viewers count
}

/// A proofreading project: a `.proofproject` file (JSON) in a folder that also
/// holds the scans, the text files and a `reviews/` folder.
final class Project {
    static let fileExtension = "proofproject"

    let fileURL: URL
    let folder: URL
    let title: String
    let author: String
    let volumes: [Volume]
    let textFiles: [String]
    let pageMap: [String: PageLocation]
    let stylesURL: URL?
    let guideURL: URL?
    let reviewsDir: URL
    let scanCrop: String
    /// "quarto" (Markdown with page markers) or "page-files" (one file per printed page).
    let textFormat: String
    /// For page files: the folder of ready-made HTML, one `<text path>.html` per page.
    let renderedDir: URL

    var isPageFiles: Bool { textFormat == "page-files" }

    /// `url` may be the project file or a folder containing one.
    init(url: URL) throws {
        var file = url
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw ProofError("Couldn't find \(url.path).")
        }
        if isDir.boolValue {
            let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            guard let f = items.first(where: { $0.pathExtension == Project.fileExtension }) else {
                throw ProofError("The folder “\(url.lastPathComponent)” has no .\(Project.fileExtension) file in it.")
            }
            file = f
        }
        let data = try Data(contentsOf: file)
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              j["format"] as? String == "proofreader-project" else {
            throw ProofError("“\(file.lastPathComponent)” isn't a Proofreader project file.")
        }
        fileURL = file
        folder = file.deletingLastPathComponent()
        title = j["title"] as? String ?? file.deletingPathExtension().lastPathComponent
        author = j["author"] as? String ?? ""
        let base = folder
        func resolve(_ rel: String?) -> URL? {
            guard let rel, !rel.isEmpty else { return nil }
            return rel.hasPrefix("/") ? URL(fileURLWithPath: rel) : base.appendingPathComponent(rel)
        }
        volumes = (j["volumes"] as? [[String: Any]] ?? []).map {
            Volume(id: $0["id"] as? String ?? "v1",
                   label: $0["label"] as? String ?? "",
                   scan: resolve($0["scan"] as? String),
                   markerPrefix: $0["markerPrefix"] as? String,
                   pdfOffset: $0["pdfOffset"] as? Int)
        }
        textFiles = j["text"] as? [String] ?? []
        var map: [String: PageLocation] = [:]
        for (k, v) in j["pages"] as? [String: [String: Any]] ?? [:] {
            if let vol = v["volume"] as? String, let n = v["pdfPage"] as? Int {
                map[k] = PageLocation(volume: vol, pdfPage: n)
            }
        }
        pageMap = map
        stylesURL = resolve(j["styles"] as? String)
        guideURL = resolve(j["guide"] as? String)
        reviewsDir = resolve(j["reviews"] as? String) ?? base.appendingPathComponent("reviews")
        scanCrop = j["scanCrop"] as? String ?? "largest-image"
        textFormat = j["textFormat"] as? String ?? "quarto"
        renderedDir = resolve(j["rendered"] as? String) ?? base.appendingPathComponent("rendered")
        if !["quarto", "page-files"].contains(textFormat) {
            throw ProofError("The project's text format “\(textFormat)” isn't one this version of Proofreader knows.")
        }
        if volumes.isEmpty { throw ProofError("The project file lists no volumes.") }
        if textFiles.isEmpty { throw ProofError("The project file lists no text files.") }
    }

    func textURL(_ rel: String) -> URL {
        rel.hasPrefix("/") ? URL(fileURLWithPath: rel) : folder.appendingPathComponent(rel)
    }

    func volume(_ id: String) -> Volume? { volumes.first { $0.id == id } }

    /// For page files: the ready-made HTML of the page in text file `rel`.
    func renderedURL(_ rel: String) -> URL {
        let r = rel.hasPrefix("/") ? (rel as NSString).lastPathComponent : rel
        return renderedDir.appendingPathComponent(r + ".html")
    }

    /// Where a page's scan is: the page map first, then the volumes' offset rules.
    func location(of key: String) -> PageLocation? {
        if let loc = pageMap[key] { return loc }
        for v in volumes {
            if let p = v.markerPrefix, let off = v.pdfOffset, key.hasPrefix(p),
               let n = Int(key.dropFirst(p.count)) {
                return PageLocation(volume: v.id, pdfPage: n + off)
            }
        }
        return nil
    }

    func volumeId(of key: String) -> String {
        if let loc = location(of: key) { return loc.volume }
        if let v = volumes.first(where: { $0.markerPrefix.map(key.hasPrefix) ?? false }) { return v.id }
        return volumes[0].id
    }
}
