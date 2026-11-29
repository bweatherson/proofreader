import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    var window: NSWindow!
    var web: WebController!
    private var pendingURL: URL?
    private var launched = false
    private var closeConfirmed = false
    private let defaults = UserDefaults.standard
    private let recentMenu = NSMenu(title: "Open Recent")

    var reviewerName: String {
        (defaults.string(forKey: "reviewerName") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var recent: [String] { defaults.stringArray(forKey: "recentProjects") ?? [] }

    // MARK: launch and quit

    func applicationWillFinishLaunching(_ n: Notification) { buildMenus() }

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 920),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.minSize = NSSize(width: 960, height: 600)
        window.title = "Proofreader"
        window.delegate = self
        window.isReleasedWhenClosed = false
        web = WebController(app: self)
        window.contentView = web.webView
        if !window.setFrameUsingName("ProofreaderMain") { window.center() }
        window.setFrameAutosaveName("ProofreaderMain")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        launched = true
        if let u = pendingURL {
            openProject(u)
        } else if let last = recent.first, FileManager.default.fileExists(atPath: last) {
            openProject(URL(fileURLWithPath: last))
        } else {
            web.showWelcome()
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let u = urls.first else { return }
        if !launched { pendingURL = u; return }
        confirmDiscard { self.openProject(u) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if closeConfirmed || web == nil { return .terminateNow }
        confirmDiscard({ NSApp.reply(toApplicationShouldTerminate: true) },
                       cancelled: { NSApp.reply(toApplicationShouldTerminate: false) })
        return .terminateLater
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closeConfirmed { return true }
        confirmDiscard { self.closeConfirmed = true; self.window.close() }
        return false
    }

    // MARK: projects

    func openProject(_ url: URL) {
        guard let name = ensureName() else { if web.session == nil { web.showWelcome() }; return }
        do {
            let project = try Project(url: url)
            let session = Session(project: project, reviewer: name, renderer: web.renderer)
            web.show(session)
            addRecent(project.fileURL.path)
            window.title = project.title
            window.representedURL = project.fileURL
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't open the project"
            a.informativeText = error.localizedDescription
            a.alertStyle = .warning
            a.runModal()
            if web.session == nil { web.showWelcome() }
        }
    }

    func showOpenPanel() {
        confirmDiscard {
            let p = NSOpenPanel()
            p.message = "Choose a project file (.proofproject) or the folder it's in."
            p.prompt = "Open"
            p.canChooseFiles = true
            p.canChooseDirectories = true
            p.allowsMultipleSelection = false
            p.allowedContentTypes = [UTType(filenameExtension: Project.fileExtension) ?? .json, .folder]
            p.beginSheetModal(for: self.window) { r in
                if r == .OK, let u = p.url { self.openProject(u) }
            }
        }
    }

    private func addRecent(_ path: String) {
        var r = recent.filter { $0 != path }
        r.insert(path, at: 0)
        defaults.set(Array(r.prefix(8)), forKey: "recentProjects")
    }

    func forgetRecent(_ path: String) {
        defaults.set(recent.filter { $0 != path }, forKey: "recentProjects")
    }

    func welcomeInfo() -> [String: Any] {
        let items = recent.map { path -> [String: Any] in
            let url = URL(fileURLWithPath: path)
            var title = url.deletingPathExtension().lastPathComponent
            if let d = try? Data(contentsOf: url),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let t = j["title"] as? String { title = t }
            return ["path": path, "title": title, "folder": url.deletingLastPathComponent().path,
                    "exists": FileManager.default.fileExists(atPath: path)]
        }
        return ["name": reviewerName, "recent": items,
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"]
    }

    // MARK: the proofreader's name

    /// The saved name, or ask for one. nil if the person cancels.
    private func ensureName() -> String? {
        if !reviewerName.isEmpty { return reviewerName }
        return askName(first: true)
    }

    private func askName(first: Bool) -> String? {
        let a = NSAlert()
        a.messageText = first ? "Welcome to Proofreader. What's your name?" : "Change your name"
        a.informativeText = "Your marks and suggestions are saved under this name, so the editor can see who checked each page. Use the same name every time."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = reviewerName
        field.placeholderString = "First and last name"
        a.accessoryView = field
        a.addButton(withTitle: first ? "Continue" : "Change")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        while true {
            guard a.runModal() == .alertFirstButtonReturn else { return nil }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                defaults.set(name, forKey: "reviewerName")
                return name
            }
            NSSound.beep()
        }
    }

    @objc func changeName(_ sender: Any?) {
        confirmDiscard {
            let old = self.reviewerName
            guard let name = self.askName(first: false), name != old else { return }
            if let s = self.web.session { self.openProject(s.project.fileURL) } else { self.web.showWelcome() }
        }
    }

    // MARK: menu actions

    @objc func openDocument(_ sender: Any?) { showOpenPanel() }

    @objc func openRecentItem(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        confirmDiscard { self.openProject(URL(fileURLWithPath: path)) }
    }

    @objc func closeProject(_ sender: Any?) {
        confirmDiscard {
            self.web.showWelcome()
            self.window.title = "Proofreader"
            self.window.representedURL = nil
        }
    }

    @objc func revealProject(_ sender: Any?) {
        guard let s = web.session else { return }
        NSWorkspace.shared.activateFileViewerSelecting([s.project.fileURL])
    }

    @objc func revealReviewFile(_ sender: Any?) {
        guard let s = web.session else { return }
        let f = s.reviewFile
        if FileManager.default.fileExists(atPath: f.path) {
            NSWorkspace.shared.activateFileViewerSelecting([f])
        } else {
            let a = NSAlert()
            a.messageText = "You haven't marked any pages yet"
            a.informativeText = "Your work will be saved in \(f.path) once you mark a page or make a suggestion."
            a.runModal()
        }
    }

    @objc func showGuide(_ sender: Any?) { web.evaluate("window.proofShowGuide && proofShowGuide()") }
    @objc func goToPage(_ sender: Any?) { web.evaluate("window.proofFocusJump && proofFocusJump()") }

    @objc func zoomIn(_ sender: Any?) { setZoom(web.webView.pageZoom * 1.1) }
    @objc func zoomOut(_ sender: Any?) { setZoom(web.webView.pageZoom / 1.1) }
    @objc func actualSize(_ sender: Any?) { setZoom(1) }
    private func setZoom(_ z: CGFloat) {
        let z = min(max(z, 0.6), 2.5)
        web.webView.pageZoom = z
        defaults.set(Double(z), forKey: "pageZoom")
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(closeProject(_:)), #selector(revealProject(_:)), #selector(revealReviewFile(_:)),
             #selector(showGuide(_:)), #selector(goToPage(_:)):
            return web?.session != nil
        default:
            return true
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        for path in recent {
            let it = NSMenuItem(title: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                                action: #selector(openRecentItem(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = path
            it.toolTip = path
            menu.addItem(it)
        }
        if recent.isEmpty { menu.addItem(withTitle: "No Recent Projects", action: nil, keyEquivalent: "") }
    }

    /// Run `then` unless the page holds an unsaved suggestion and the person
    /// chooses to keep it.
    func confirmDiscard(_ then: @escaping () -> Void, cancelled: (() -> Void)? = nil) {
        guard let web else { then(); return }
        web.isDirty { dirty in
            if !dirty { then(); return }
            let a = NSAlert()
            a.messageText = "Discard your unsaved suggestion?"
            a.informativeText = "You've started a suggestion on this page but haven't saved it."
            a.addButton(withTitle: "Discard")
            a.addButton(withTitle: "Keep Editing")
            if a.runModal() == .alertFirstButtonReturn { then() } else { cancelled?() }
        }
    }

    // MARK: menus

    private func buildMenus() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            item.submenu = m
            main.addItem(item)
            return m
        }
        func add(_ m: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods
            it.target = target
            m.addItem(it)
        }

        let appMenu = submenu("Proofreader")
        add(appMenu, "About Proofreader", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        appMenu.addItem(.separator())
        add(appMenu, "Change Your Name…", #selector(changeName(_:)), target: self)
        appMenu.addItem(.separator())
        add(appMenu, "Hide Proofreader", #selector(NSApplication.hide(_:)), "h")
        add(appMenu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(appMenu, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        appMenu.addItem(.separator())
        add(appMenu, "Quit Proofreader", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        add(file, "Open Project…", #selector(openDocument(_:)), "o", target: self)
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = recentMenu
        recentMenu.delegate = self
        file.addItem(recentItem)
        add(file, "Close Project", #selector(closeProject(_:)), "w", [.command, .shift], target: self)
        file.addItem(.separator())
        add(file, "Show Project in Finder", #selector(revealProject(_:)), target: self)
        add(file, "Show My Review File in Finder", #selector(revealReviewFile(_:)), target: self)
        file.addItem(.separator())
        add(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")

        let edit = submenu("Edit")
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

        let view = submenu("View")
        add(view, "Go to Page…", #selector(goToPage(_:)), "g", target: self)
        view.addItem(.separator())
        add(view, "Actual Size", #selector(actualSize(_:)), "0", target: self)
        add(view, "Zoom In", #selector(zoomIn(_:)), "+", target: self)
        add(view, "Zoom Out", #selector(zoomOut(_:)), "-", target: self)
        view.addItem(.separator())
        add(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let win = submenu("Window")
        add(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(win, "Zoom", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = win

        let help = submenu("Help")
        add(help, "Proofreading Guide", #selector(showGuide(_:)), "?", target: self)
        NSApp.helpMenu = help

        NSApp.mainMenu = main
    }
}
