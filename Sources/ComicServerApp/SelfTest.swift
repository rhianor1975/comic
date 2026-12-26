import ComicReaderCore
import CoreGraphics
import Foundation

/// Library rules checked on a throwaway folder of image-only comics.
enum ServerSelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool) { print("  [\(pass ? "PASS" : "FAIL")] \(name)"); if !pass { ok = false } }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("comicserver-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("comics"), data = tmp.appendingPathComponent("data")
        func make(_ rel: String, _ shade: CGFloat, accent: Bool = false) {
            let u = root.appendingPathComponent(rel), pages = tmp.appendingPathComponent("p\(UUID().uuidString)")
            try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! fm.createDirectory(at: pages, withIntermediateDirectories: true)
            for i in 1...3 {
                let c = CGContext(data: nil, width: 60, height: 90, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                c.setFillColor(CGColor(red: shade, green: CGFloat(i) / 4, blue: 0.4, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
                try! jpegData(c.makeImage()!, maxPixel: nil, quality: 0.9)!.write(to: pages.appendingPathComponent(accent ? "[HQ] Capitão \(i).jpg" : "\(i).jpg"))
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
            // 7z goes through bsdtar like RAR does, so it exercises the same page-name handling.
            p.arguments = ["-cf", u.path, "--format", accent ? "7zip" : "zip", "-C", pages.path, "."]
            p.environment = ["LC_ALL": "en_US.UTF-8"]
            try! p.run(); p.waitUntilExit()
        }
        make("Hulk/Hulk 10.cbz", 0.1); make("Hulk/Hulk 2.cbz", 0.2); make("Hulk/Hulk 1.cbz", 0.3)
        make("Hulk/Anuais/Anual 1.cbz", 0.4); make("Capitão América/Capitão 1.cb7", 0.5, accent: true)
        make("Hulk/wrong.cbz", 0.6, accent: true)   // 7z inside, .cbz outside
        try! Data("not a comic".utf8).write(to: root.appendingPathComponent("Hulk/broken.cbr"))

        var lib = Library(folders: [root], dataDir: data)
        lib.scan()
        let hulk = lib.folder("Hulk")
        check("folders as on disk", lib.folder("")?.folders == ["Capitão América", "Hulk"] && hulk?.folders == ["Hulk/Anuais"])
        check("Finder order (1, 2, 10)", hulk?.comics.filter { $0.contains("Hulk ") } == ["Hulk/Hulk 1.cbz", "Hulk/Hulk 2.cbz", "Hulk/Hulk 10.cbz"])
        check("counts include subfolders", hulk?.count == 6)
        check("cover made", lib.cover("Hulk/Hulk 1.cbz") != nil && lib.record("Hulk/Hulk 1.cbz")?.pages == 3)
        check("accents and brackets in page names", lib.cover("Capitão América/Capitão 1.cb7") != nil)
        check("wrong extension still opens", lib.cover("Hulk/wrong.cbz") != nil)
        check("broken file marked, not fatal", lib.cover("Hulk/broken.cbr") == nil && lib.record("Hulk/broken.cbr")?.unreadable == true)
        check("search ignores accents and case", lib.search("CAPITAO", in: "").comics.count == 1)
        check("search stays in the folder", lib.search("capitao", in: "Hulk").comics.isEmpty)
        check("nothing outside the library", lib.fileURL("../data/config.json") == nil && lib.fileURL("/etc/passwd") == nil)

        lib.setProgress("Hulk/Hulk 1.cbz", page: 1, pages: 3)
        check("continue half-read comic", lib.continueReading(in: "Hulk") == "Hulk/Hulk 1.cbz")
        lib.setProgress("Hulk/Hulk 1.cbz", page: 2, pages: 3)
        check("then the next one", lib.progress(of: "Hulk/Hulk 1.cbz")?.finished == true && lib.continueReading(in: "") == "Hulk/Hulk 2.cbz")

        try! fm.moveItem(at: root.appendingPathComponent("Hulk/Hulk 1.cbz"), to: root.appendingPathComponent("Moved.cbz"))
        lib.scan()
        _ = lib.cover("Moved.cbz")
        check("progress follows a moved file", lib.progress(of: "Moved.cbz")?.finished == true && lib.record("Hulk/Hulk 1.cbz") == nil)
        lib.stop()
        lib = Library(folders: [root], dataDir: data)
        check("remembered after a restart", lib.progress(of: "Moved.cbz")?.finished == true && lib.folder("Hulk")?.count == 5)

        let away = tmp.appendingPathComponent("away")
        try! fm.moveItem(at: root, to: away)
        lib.scan()
        check("missing share keeps the library", !lib.status().offline.isEmpty && lib.folder("Hulk")?.count == 5)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        lib.scan()
        check("empty mount point keeps the library", !lib.status().offline.isEmpty && lib.folder("Hulk")?.count == 5)

        // A page name with an accent from before Unicode, as many old scans have (a hand-made tar, as no Mac disk allows it).
        let page = jpegData(CGContext(data: nil, width: 60, height: 90, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!, maxPixel: nil, quality: 0.9)!
        var head = [UInt8](repeating: 0, count: 512)
        func put(_ b: [UInt8], _ at: Int) { head.replaceSubrange(at..<at + b.count, with: b) }
        put(Array("Her".utf8) + [0xA2] + Array("is [1].jpg".utf8), 0)
        put(Array("0000644".utf8), 100)
        put(Array(String(format: "%011o", page.count).utf8), 124); put(Array("00000000000".utf8), 136)
        put(Array("        ".utf8), 148); head[156] = 0x30
        put(Array(String(format: "%06o", head.reduce(0) { $0 + Int($1) }).utf8) + [0, 0x20], 148)
        let old = tmp.appendingPathComponent("old.cb7")
        try! (Data(head) + page + Data(count: (512 - page.count % 512) % 512 + 1024)).write(to: old)
        check("page names with old accents", (try? ComicBook(url: old).image(at: 0)) != nil)

        // Comics packed inside another archive: one, and several with something else among them.
        func pack(_ files: [String], _ name: String) -> URL {
            let out = tmp.appendingPathComponent(name), p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
            p.arguments = ["-cf", out.path, "--format", "7zip", "-C", away.appendingPathComponent("Hulk").path] + files
            try! p.run(); p.waitUntilExit()
            return out
        }
        let one = try? ComicBook(url: pack(["Hulk 2.cbz"], "one.7z"))
        check("a comic packed inside an archive", one?.pageCount == 3 && (try? one?.image(at: 2)) != nil)
        let several = try? ComicBook(url: pack(["Hulk 10.cbz", "broken.cbr", "Hulk 2.cbz"], "several.7z"))
        check("several packed together, in order", several?.pageCount == 6 && several?.pageName(at: 0).hasPrefix("Hulk 2/") == true
            && several?.pageName(at: 5).hasPrefix("Hulk 10/") == true && (try? several?.image(at: 5)) != nil)
        check("nothing to read inside", (try? ComicBook(url: pack(["broken.cbr"], "none.7z"))) == nil)

        // Two folders side by side, one of them away.
        lib.stop()
        let manga = tmp.appendingPathComponent("Manga")
        try! fm.createDirectory(at: manga.appendingPathComponent("Naruto"), withIntermediateDirectories: true)
        try! fm.copyItem(at: away.appendingPathComponent("Hulk/Hulk 2.cbz"), to: manga.appendingPathComponent("Naruto/Naruto 1.cbz"))
        let both = Library(folders: [root, manga], dataDir: data)
        check("each folder keeps its own index", both.record("comics/Moved.cbz")?.pages == 3)
        both.scan()
        check("two folders at the top", both.folder("")?.folders == ["comics", "Manga"] && both.folder("Manga/Naruto")?.count == 1 && both.folder("")?.count == 8)
        check("one drive away, the other still works", both.status().offline == ["comics"] && both.folder("comics/Hulk")?.count == 5 && both.cover("Manga/Naruto/Naruto 1.cbz") != nil)
        check("nothing outside two folders", both.fileURL("Manga/../data/x") == nil && both.fileURL("Manga") == nil)
        both.stop()
        let back = Library(folders: [manga], dataDir: data)
        check("one folder again, back at the top", back.folder("")?.folders == ["Naruto"] && back.record("Naruto/Naruto 1.cbz")?.pages == 3)
        back.stop()

        // The password.
        let api = API()
        func ask(_ method: String, _ path: String, _ json: [String: Any] = [:], cookie: String = "") -> Response {
            api.handle(Request(method: method, path: path, query: [:], headers: ["cookie": cookie], body: try! JSONSerialization.data(withJSONObject: json)))
        }
        check("open to all without a password", ask("GET", "/api/settings").status == 200)
        let set = ask("POST", "/api/password", ["new": "Capitão 1"])
        let ticket = set.cookie?.components(separatedBy: ";").first ?? ""
        check("password locks everything", ["/api/tree", "/api/folder", "/page", "/cover", "/api/settings", "/api/comic"].allSatisfy { ask("GET", $0).status == 401 }
            && ask("POST", "/api/progress").status == 401 && ask("POST", "/api/password", ["new": "mine"]).status == 401)
        check("this device stays signed in", ask("GET", "/api/settings", cookie: "a=b; " + ticket).status == 200)
        check("wrong password refused, right one works", ask("POST", "/api/login", ["password": "Capitao 1"]).status == 403
            && ask("POST", "/api/login", ["password": "Capita\u{0303}o 1"]).cookie?.hasPrefix(ticket) == true)
        check("changing it needs the present one", ask("POST", "/api/password", ["new": "other", "current": "no"], cookie: ticket).status == 403)
        _ = ask("POST", "/api/password", ["new": "other", "current": "Capitão 1"], cookie: ticket)
        check("changing it signs others out", ask("GET", "/api/settings", cookie: ticket).status == 401)
        for _ in 0..<20 { _ = ask("POST", "/api/login", ["password": "guess"]) }
        check("guessing is stopped", ask("POST", "/api/login", ["password": "other"]).status == 429)
        api.setPassword(nil)
        check("removed from the menu", ask("GET", "/api/settings").status == 200)

        // The simple reader's store: old saves are found, and follow the file afterwards.
        let comic = away.appendingPathComponent("Moved.cbz"), store = PanelStore(root: tmp.appendingPathComponent("books"))
        var s = BookState(); s.lastPage = 2
        store.save(s, forBook: comic)
        let renamed = away.appendingPathComponent("Renamed.cbz")
        try! fm.moveItem(at: comic, to: renamed)
        check("reader keeps its page after a rename", store.load(forBook: renamed).lastPage == 2)
        return ok
    }
}
