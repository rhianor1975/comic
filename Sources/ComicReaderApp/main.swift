import AppKit
import ComicReaderCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controllers: [ReaderWindowController] = []
    private var pendingOpen: [URL] = []
    private var didLaunch = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        didLaunch = true
        NSApp.activate(ignoringOtherApps: true)
        // Open files passed on the command line (handy for testing / "Open with").
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if args.isEmpty && pendingOpen.isEmpty {
            // No document: show an empty window.
            let c = ReaderWindowController()
            controllers.append(c)
            c.window?.title = "Comic — ⌘O to open a comic"
            c.window?.makeKeyAndOrderFront(nil)
        } else {
            for a in args {
                openFile(URL(fileURLWithPath: (a as NSString).expandingTildeInPath))
            }
        }
        for u in pendingOpen { openFile(u) }
        pendingOpen.removeAll()

        // Headless self-test: COMICREADER_AUTOPLAY="guided,next,next,fitPage,next" drives the
        // reader through a scripted sequence and logs state, so the whole pipeline can be
        // exercised without a human at the keyboard.
        if let script = ProcessInfo.processInfo.environment["COMICREADER_AUTOPLAY"] {
            runAutoplay(script)
        }
    }

    private func log(_ s: String) {
        FileHandle.standardError.write(("AUTOPLAY " + s + "\n").data(using: .utf8)!)
    }

    private func runAutoplay(_ script: String) {
        let steps = script.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        let delayPerStep = 0.55
        let holdAfter = 1.0
        var i = 0
        func step() {
            guard let c = controllers.last else { return }
            if i >= steps.count {
                self.log("FINAL " + c.debugState())
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
                return
            }
            let cmd = steps[i]
            i += 1
            switch cmd {
            case "next": c.actionNextPage(nil)
            case "prev": c.actionPreviousPage(nil)
            case "guided": c.actionGuidedMode(nil)
            case "fitPage": c.actionFitPage(nil)
            case "fitWidth": c.actionFitWidth(nil)
            case "scroll": c.actionScrollMode(nil)
            case "spread": c.actionToggleSpread(nil)
            case "editor": c.actionTogglePanelEditor(nil)
            case "manga": c.actionToggleDirection(nil)
            case "zoomin": c.actionZoomIn(nil)
            case "zoomout": c.actionZoomOut(nil)
            case "reset": c.actionResetZoom(nil)
            case "space": c.simulateKey(49, " ")
            case "shiftspace": c.simulateKey(49, " ")
            case "left": c.simulateKey(123, "\u{F702}")
            case "right": c.simulateKey(124, "\u{F703}")
            case "up": c.simulateKey(126, "\u{F700}")
            case "down": c.simulateKey(125, "\u{F701}")
            case "pageup": c.simulateKey(116, "\u{F72C}")
            case "pagedown": c.simulateKey(121, "\u{F72D}")
            case "help": c.actionShowControls(nil)
            case "bg": c.actionToggleAdaptiveBackground(nil)
            case "nextComic": c.actionNextComic(nil)
            case "previousComic": c.actionPreviousComic(nil)
            case "look": c.actionCycleLook(nil)
            case "status": c.actionToggleStatusBar(nil)
            case "firstpage": c.actionFirstPage(nil)
            case "lastpage": c.actionLastPage(nil)
            default: self.log("unknown step: \(cmd)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delayPerStep) {
                self.log("step \(cmd) -> " + (self.controllers.last?.debugState() ?? "no controller"))
                step()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + holdAfter) { step() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if !didLaunch {
            pendingOpen.append(contentsOf: urls)
            return
        }
        for u in urls { openFile(u) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            let c = ReaderWindowController()
            controllers.append(c)
            c.window?.title = "Comic — ⌘O to open a comic"
            c.window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        openFile(URL(fileURLWithPath: filename))
        return true
    }

    // MARK: Opening files

    private func currentController() -> ReaderWindowController {
        if let key = controllers.last(where: { $0.window?.isKeyWindow == true }) { return key }
        if let c = controllers.last { return c }
        let c = ReaderWindowController()
        controllers.append(c)
        return c
    }

    private func openFile(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        controllers.removeAll { $0.window?.isVisible == false }
        let c = currentController()
        c.open(url: url)
    }

    @objc func actionOpenDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsOtherFileTypes = true
        panel.prompt = "Open"
        if panel.runModal() == .OK {
            let urls = panel.urls
            for u in urls { openFile(u) }
        }
    }

    @objc func actionOpenFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Folder"
        if panel.runModal() == .OK {
            let urls = panel.urls
            for u in urls { openFile(u) }
        }
    }

    @objc func actionCloseWindow(_ sender: Any?) {
        NSApp.keyWindow?.performClose(nil)
    }

    /// Forward menu actions to the key window's controller.
    private func forward(_ sel: String) {
        if let wc = NSApp.keyWindow?.windowController as? ReaderWindowController {
            wc.perform(NSSelectorFromString(sel), with: nil)
        } else if let c = controllers.last {
            c.perform(NSSelectorFromString(sel), with: nil)
        }
    }

    // MARK: Menu

    private func item(_ title: String, _ action: String?, _ key: String,
                      _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action.map { Selector($0) } ?? nil, keyEquivalent: key)
        it.keyEquivalentModifierMask = mods
        it.target = self
        return it
    }

    private func fwd(_ title: String, _ sel: String, _ key: String,
                     _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: #selector(forwardAction(_:)), keyEquivalent: key)
        it.keyEquivalentModifierMask = mods
        it.target = self
        it.representedObject = sel
        return it
    }

    @objc private func forwardAction(_ sender: NSMenuItem) {
        if let sel = sender.representedObject as? String {
            forward(sel)
        }
    }

    private func buildMenu() {
        let main = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Comic",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Comic", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Comic", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        // File menu
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(item("Open…", "actionOpenDocument:", "o"))
        fileMenu.addItem(item("Open Folder…", "actionOpenFolder:", "O", [.command, .shift]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Close Window", "actionCloseWindow:", "w"))
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        // View menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(fwd("Fit Page", "actionFitPage:", "1"))
        viewMenu.addItem(fwd("Fit Width", "actionFitWidth:", "2"))
        viewMenu.addItem(fwd("Guided Panel Mode", "actionGuidedMode:", "3"))
        viewMenu.addItem(fwd("Scroll Mode", "actionScrollMode:", "4"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(fwd("Zoom In", "actionZoomIn:", "="))
        viewMenu.addItem(fwd("Zoom Out", "actionZoomOut:", "-"))
        viewMenu.addItem(fwd("Reset Zoom", "actionResetZoom:", "0"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(fwd("Adaptive Background", "actionToggleAdaptiveBackground:", "b"))
        viewMenu.addItem(fwd("Next Look", "actionCycleLook:", "l"))
        viewMenu.addItem(fwd("Status Bar", "actionToggleStatusBar:", "s"))
        viewMenu.addItem(fwd("Show Controls", "actionShowControls:", "/"))
        viewMenu.addItem(fwd("Panel Editor", "actionTogglePanelEditor:", "e"))
        viewMenu.addItem(fwd("Double Page Spread", "actionToggleSpread:", "d"))
        viewMenu.addItem(fwd("Right-to-Left (Manga)", "actionToggleDirection:", "m"))
        viewMenu.addItem(.separator())
        let fs = NSMenuItem(title: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.command, .control]
        fs.target = nil
        viewMenu.addItem(fs)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        // Go menu
        let goItem = NSMenuItem()
        let goMenu = NSMenu(title: "Go")
        goMenu.addItem(fwd("Next Page", "actionNextPage:", "]", [.command]))
        goMenu.addItem(fwd("Previous Page", "actionPreviousPage:", "[", [.command]))
        goMenu.addItem(.separator())
        goMenu.addItem(fwd("First Page", "actionFirstPage:", "1", [.command, .shift]))
        goMenu.addItem(fwd("Last Page", "actionLastPage:", "9", [.command, .shift]))
        goMenu.addItem(fwd("Go to Page…", "actionGoToPage:", "g"))
        goMenu.addItem(.separator())
        goMenu.addItem(fwd("Next Comic", "actionNextComic:", "]", [.command, .shift]))
        goMenu.addItem(fwd("Previous Comic", "actionPreviousComic:", "[", [.command, .shift]))
        goItem.submenu = goMenu
        main.addItem(goItem)

        // Window menu
        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "9")
        winItem.submenu = winMenu
        main.addItem(winItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = winMenu
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
