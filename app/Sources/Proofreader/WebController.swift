import AppKit
import WebKit

/// The app's window content: a web view showing ui/welcome.html or
/// ui/review.html, plus the bridge those pages use to reach the project.
///
/// - proof://app/...            files from the app's ui folder
/// - proof://app/project.css    the project's stylesheet
/// - proof://scan/TOKEN/KEY.png a page scan (?full=1 for the zoomed size)
/// - window.webkit.messageHandlers.proof.postMessage({op, ...}) for everything
///   else; it resolves to a JSON string.
final class WebController: NSObject, WKScriptMessageHandlerWithReply, WKURLSchemeHandler,
    WKUIDelegate, WKNavigationDelegate
{
    private(set) var webView: WKWebView!
    weak var app: AppDelegate?
    private(set) var session: Session?
    let renderer = Renderer()
    /// Changes with each project opened, so scans from another project aren't reused.
    private var scanToken = UUID().uuidString
    private let work = DispatchQueue(label: "proofreader.work", qos: .userInitiated)
    private let scanQueue = DispatchQueue(label: "proofreader.scans", qos: .userInitiated)
    private var stopped = Set<ObjectIdentifier>()
    private var titleObservation: NSKeyValueObservation?

    private let uiDir: URL = {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("ui"),
           FileManager.default.fileExists(atPath: r.appendingPathComponent("review.html").path) { return r }
        // running from the source tree (swift run)
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ui")
    }()

    init(app: AppDelegate) {
        self.app = app
        super.init()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(self, forURLScheme: "proof")
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "proof")
        webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.isInspectable = true
        webView.setValue(false, forKey: "drawsBackground")
        if let z = UserDefaults.standard.object(forKey: "pageZoom") as? Double { webView.pageZoom = z }
        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
            if let t = wv.title, !t.isEmpty { self?.app?.window?.title = t }
        }
    }

    func showWelcome() {
        session = nil
        webView.load(URLRequest(url: URL(string: "proof://app/welcome.html")!))
    }

    func show(_ s: Session) {
        session = s
        scanToken = UUID().uuidString
        webView.load(URLRequest(url: URL(string: "proof://app/review.html")!))
    }

    func evaluate(_ js: String) { webView.evaluateJavaScript(js, completionHandler: nil) }

    /// Whether the page has a suggestion that hasn't been saved.
    func isDirty(_ done: @escaping (Bool) -> Void) {
        webView.evaluateJavaScript("typeof proofIsDirty === 'function' && proofIsDirty()") { r, _ in
            done(r as? Bool ?? false)
        }
    }

    // MARK: messages from the page

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            replyHandler(nil, "Bad request"); return
        }
        func reply(_ obj: Any) {
            guard let d = try? JSONSerialization.data(withJSONObject: obj),
                  let s = String(data: d, encoding: .utf8) else { replyHandler(nil, "Bad reply"); return }
            replyHandler(s, nil)
        }
        switch op {
        case "hello":
            reply(app?.welcomeInfo() ?? [:])
            return
        case "openPanel":
            app?.showOpenPanel(); reply([:]); return
        case "openRecent":
            if let path = body["path"] as? String { app?.openProject(URL(fileURLWithPath: path)) }
            reply([:]); return
        case "forgetRecent":
            if let path = body["path"] as? String { app?.forgetRecent(path) }
            reply(app?.welcomeInfo() ?? [:]); return
        case "changeName":
            app?.changeName(nil); reply([:]); return
        case "reveal":
            app?.revealReviewFile(nil); reply([:]); return
        default:
            break
        }
        guard let s = session else { replyHandler(nil, "No project is open."); return }
        let token = scanToken
        work.async {
            do {
                var r: [String: Any]
                switch op {
                case "project":
                    r = s.projectInfo()
                    r["scanBase"] = "proof://scan/\(token)/"
                case "states": r = s.states()
                case "page": r = try s.page(body["key"] as? String ?? "")
                case "preview":
                    r = try s.preview(body["key"] as? String ?? "", source: body["source"] as? String ?? "",
                                      notes: body["notes"] as? String ?? "")
                case "mark": r = try s.mark(body["key"] as? String ?? "", correct: body["status"] as? String == "correct")
                case "suggest":
                    r = try s.suggest(body["key"] as? String ?? "", comment: body["comment"] as? String ?? "",
                                      source: body["source"] as? String, notes: body["notes"] as? String)
                case "withdraw": r = try s.withdraw(body["id"] as? String ?? "")
                case "guide": r = s.guideHTML()
                default: throw ProofError("Unknown request \(op).")
                }
                DispatchQueue.main.async { reply(r) }
            } catch {
                DispatchQueue.main.async { replyHandler(nil, error.localizedDescription) }
            }
        }
    }

    // MARK: proof:// URLs

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let host = url.host else {
            task.didFailWithError(ProofError("Bad URL")); return
        }
        let path = url.path
        if host == "app" {
            if path == "/project.css" {
                let css = session?.project.stylesURL.flatMap { try? Data(contentsOf: $0) } ?? Data()
                respond(task, css, "text/css; charset=utf-8", cache: false)
                return
            }
            let file = uiDir.appendingPathComponent(String(path.dropFirst())).standardizedFileURL
            guard file.path.hasPrefix(uiDir.standardizedFileURL.path + "/"),
                  let data = try? Data(contentsOf: file) else {
                task.didFailWithError(ProofError("Not found: \(path)")); return
            }
            respond(task, data, mimeType(file.pathExtension), cache: false)
            return
        }
        if host == "scan" {
            // /TOKEN/KEY.png
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 2, parts[0] == scanToken, let s = session else {
                task.didFailWithError(ProofError("Not found")); return
            }
            let key = ((parts[1] as NSString).deletingPathExtension).removingPercentEncoding ?? ""
            let full = url.query?.contains("full=1") ?? false
            let id = ObjectIdentifier(task)
            scanQueue.async {
                let result = Result { try s.scans.png(project: s.project, key: key, full: full) }
                DispatchQueue.main.async {
                    defer { self.stopped.remove(id) }
                    if self.stopped.contains(id) { return }
                    switch result {
                    case .success(let data): self.respond(task, data, "image/png", cache: true)
                    case .failure(let e): task.didFailWithError(e)
                    }
                }
            }
            return
        }
        task.didFailWithError(ProofError("Not found"))
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private func respond(_ task: WKURLSchemeTask, _ data: Data, _ mime: String, cache: Bool) {
        let resp = HTTPURLResponse(url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mime, "Content-Length": String(data.count),
            "Cache-Control": cache ? "max-age=3600" : "no-store",
        ])!
        task.didReceive(resp)
        task.didReceive(data)
        task.didFinish()
    }

    private func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }

    // MARK: navigation and dialogs

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = action.request.url?.scheme ?? ""
        if scheme == "proof" || scheme == "about" { decisionHandler(.allow); return }
        if ["http", "https", "mailto"].contains(scheme), let u = action.request.url { NSWorkspace.shared.open(u) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url, ["http", "https", "mailto"].contains(u.scheme ?? "") {
            NSWorkspace.shared.open(u)
        }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "OK")
        guard let w = webView.window else { a.runModal(); completionHandler(); return }
        a.beginSheetModal(for: w) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        // "Title|Yes button" lets the page name the confirming button
        let parts = message.components(separatedBy: "|")
        let a = NSAlert()
        a.messageText = parts[0]
        a.addButton(withTitle: parts.count > 1 ? parts[1] : "OK")
        a.addButton(withTitle: "Cancel")
        guard let w = webView.window else { completionHandler(a.runModal() == .alertFirstButtonReturn); return }
        a.beginSheetModal(for: w) { r in completionHandler(r == .alertFirstButtonReturn) }
    }
}
