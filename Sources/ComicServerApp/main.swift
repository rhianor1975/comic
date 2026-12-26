import AppKit
import ComicReaderCore

/// The one place the server's name is written (the bundle name is in scripts/make-app.sh).
let appName = "Comics Server"

struct Config: Codable {
    var folder: String?      // the only folder, in settings saved by the first version
    var folders: [String]?
    var password: PasswordLock?
    var lan = false
    var port: UInt16 = 7788
}

/// Owns the settings, the library and the web server; the menu-bar app and --headless both use it.
final class Server {
    private(set) var config: Config
    private let dataDir: URL
    private let api = API()
    private var http: HTTPServer?
    var onReady: ((String?) -> Void)?   // nil when listening, otherwise the problem

    init(args: [String]) {
        func value(_ k: String) -> String? { args.firstIndex(of: k).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        dataDir = value("--data").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ComicServer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        config = (try? JSONDecoder().decode(Config.self, from: Data(contentsOf: dataDir.appendingPathComponent("config.json")))) ?? Config()
        if config.folders == nil { config.folders = config.folder.map { [$0] } }
        config.folder = nil
        let given = args.indices.dropLast().filter { args[$0] == "--folder" }.map { (args[$0 + 1] as NSString).expandingTildeInPath }
        if !given.isEmpty { config.folders = given }
        if let p = value("--port").flatMap(UInt16.init), p > 0 { config.port = p }
        if args.contains("--lan") { config.lan = true }
        api.setPassword(config.password)
        api.onPasswordChange = { [weak self] p in DispatchQueue.main.async { self?.config.password = p; self?.save() } }
    }

    var folders: [String] { config.folders ?? [] }

    var localURL: URL { URL(string: "http://127.0.0.1:\(config.port)/")! }

    func start() { openLibrary(); listen() }

    func stop() { api.library?.stop(); http?.stop() }

    /// Returns the folder that already covers this one, or that it would cover.
    func addFolder(_ u: URL) -> String? {
        let new = u.standardizedFileURL.path
        if let clash = folders.first(where: { (new + "/").hasPrefix($0 + "/") || ($0 + "/").hasPrefix(new + "/") }) { return clash }
        config.folders = folders + [new]; save(); openLibrary()
        return nil
    }

    func removeFolder(_ path: String) { config.folders = folders.filter { $0 != path }; save(); openLibrary() }

    func removePassword() { api.setPassword(nil); config.password = nil; save() }

    func setLAN(_ on: Bool) { config.lan = on; save(); listen() }

    func refresh() { DispatchQueue.global().async { [api] in api.library?.scan(retry: true) } }

    private func save() {
        let u = dataDir.appendingPathComponent("config.json")
        guard let d = try? JSONEncoder().encode(config), (try? d.write(to: u, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }

    private func openLibrary() {
        api.library?.stop()
        api.library = nil
        if folders.isEmpty { return }
        let lib = Library(folders: folders.map { URL(fileURLWithPath: $0, isDirectory: true) }, dataDir: dataDir)
        api.library = lib
        lib.startBackgroundWork()
    }

    /// Straight after a restart the port can still be held for a moment, so a refusal is tried again:
    /// for ten seconds, or for as long as it takes when started with --quiet, where nobody may be there to ask.
    private func listen(attempt: Int = 1) {
        http?.stop()
        http = nil
        func refused(_ why: String) {
            http?.stop()
            http = nil
            if attempt == 1 { FileHandle.standardError.write(Data("port \(config.port) not available, trying again: \(why)\n".utf8)) }
            if attempt >= 5, !arguments.contains("--quiet") { onReady?(why); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if let self, self.http == nil { self.listen(attempt: attempt + 1) }
            }
        }
        do {
            let h = try HTTPServer(port: config.port, lan: config.lan) { [api] in api.handle($0) }
            http = h
            h.start { [weak self, weak h] s in
                DispatchQueue.main.async {
                    guard let self, let h, self.http === h else { return }   // an earlier try
                    switch s {
                    case .ready: self.onReady?(nil)
                    case .failed(let e), .waiting(let e): refused(e.localizedDescription)
                    default: break
                    }
                }
            }
        } catch { refused(error.localizedDescription) }
    }
}

final class MenuBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let server: Server
    private var item: NSStatusItem!
    private var opened = false

    init(server: Server) { self.server = server }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "books.vertical.fill", accessibilityDescription: appName)
        let m = NSMenu()
        m.delegate = self
        item.menu = m
        server.onReady = { [weak self] problem in
            guard let self else { return }
            if let problem {
                let a = NSAlert()
                a.messageText = "\(appName) could not start"
                a.informativeText = "Port \(self.server.config.port) is not available. Is another copy running?\n\n\(problem)"
                a.runModal()
                NSApp.terminate(nil)
            } else if !self.opened {
                self.opened = true
                if self.server.folders.isEmpty { self.addFolder() }
                if !arguments.contains("--quiet") { self.openLibrary() }
            }
        }
        server.start()
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { openLibrary(); return false }
    func applicationWillTerminate(_ n: Notification) { server.stop() }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ s: Selector?, _ key: String = "") {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: key)
            i.target = self
            m.addItem(i)
        }
        add("Open Library", #selector(openLibrary), "o")
        m.addItem(.separator())
        add(server.folders.isEmpty ? "No comics folders yet" : "Comics folders:", nil)
        for f in server.folders {
            let i = NSMenuItem(title: "    " + (f as NSString).abbreviatingWithTildeInPath, action: nil, keyEquivalent: "")
            let sub = NSMenu(), remove = NSMenuItem(title: "Remove from Library", action: #selector(removeFolder(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = f
            sub.addItem(remove)
            i.submenu = sub
            m.addItem(i)
        }
        add("Add Comics Folder…", #selector(addFolder))
        add("Look for New Comics", #selector(refresh), "r")
        m.addItem(.separator())
        add("Allow Other Devices on My Network", #selector(toggleLAN))
        m.items.last?.state = server.config.lan ? .on : .off
        if server.config.lan { add("On other devices: http://\(ProcessInfo.processInfo.hostName):\(server.config.port)", nil) }
        if server.config.password != nil { add("Remove Password", #selector(removePassword)) }
        m.addItem(.separator())
        add("Quit \(appName)", #selector(quit), "q")
    }

    @objc func openLibrary() { NSWorkspace.shared.open(server.localURL) }
    @objc func refresh() { server.refresh() }
    @objc func toggleLAN() { server.setLAN(!server.config.lan) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func removePassword() { server.removePassword() }
    @objc func removeFolder(_ i: NSMenuItem) { if let f = i.representedObject as? String { server.removeFolder(f) } }
    @objc func addFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.message = "Choose a folder that holds comics. Nothing in it is ever changed."
        p.prompt = "Use This Folder"
        if p.runModal() == .OK, let u = p.url, let clash = server.addFolder(u) {
            let a = NSAlert()
            a.messageText = "That folder is already covered"
            a.informativeText = "It overlaps with \((clash as NSString).abbreviatingWithTildeInPath). Remove that one first if you want this one instead."
            a.runModal()
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--selftest") { exit(ServerSelfTest.run() ? 0 : 1) }
let server = Server(args: arguments)
if arguments.contains("--headless") {
    server.onReady = { problem in
        if let problem { print("could not start: \(problem)"); exit(1) }
        print("\(appName) is at \(server.localURL)"); fflush(stdout)
    }
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler { server.stop(); exit(0) }
    term.resume()
    server.start()
    RunLoop.main.run()
} else {
    let app = NSApplication.shared
    let delegate = MenuBarApp(server: server)
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
