import ComicReaderCore
import Foundation

/// Turns browser requests into library answers.
final class API {
    var library: Library?
    /// nil means no password. Set from the main thread or a request, so always under `lock`.
    private var password: PasswordLock?
    var onPasswordChange: ((PasswordLock?) -> Void)?
    private var wrongTries: [Date] = []

    var currentPassword: PasswordLock? { lock.withLock { password } }
    func setPassword(_ p: PasswordLock?) { lock.withLock { password = p; wrongTries = [] } }

    /// Checks a typed password; nil if right. Twenty wrong ones in five minutes and it stops listening for a while.
    private func problem(with typed: String, _ gate: PasswordLock) -> Response? {
        let now = Date()
        let tooMany = lock.withLock { () -> Bool in
            wrongTries.removeAll { now.timeIntervalSince($0) > 300 }
            return wrongTries.count >= 20
        }
        if tooMany { return .error(429, "Too many wrong passwords. Try again in five minutes.") }
        if gate.opens(with: typed) { return nil }
        lock.withLock { wrongTries.append(now) }
        return .error(403, "That's not the password")
    }

    private func passwordRequest(_ r: Request) -> Response {
        guard let b = body(r) else { return .error(400, "Bad request") }
        let gate = currentPassword
        if r.path == "/api/login" {
            guard let gate else { return .json(["ok": true]) }
            if let p = problem(with: b["password"] as? String ?? "", gate) { return p }
            var ok = Response.json(["ok": true]); ok.cookie = gate.cookie
            return ok
        }
        // Setting, changing or removing it needs the present one, even on a signed-in device.
        if let gate, let p = problem(with: b["current"] as? String ?? "", gate) { return p }
        let new = b["new"] as? String ?? ""
        guard new.isEmpty || new.count >= 4 else { return .error(422, "Use at least 4 characters") }
        let next = new.isEmpty ? nil : PasswordLock(new)
        setPassword(next)
        onPasswordChange?(next)
        var ok = Response.json(["ok": true])
        ok.cookie = next?.cookie ?? "comics=; Path=/; Max-Age=0"
        return ok
    }
    private let lock = NSLock()
    private var open: [(key: String, book: ComicBook)] = []   // most recent last

    func handle(_ r: Request) -> Response {
        if r.path == "/" { return Response(type: "text/html; charset=utf-8", body: Data(webPage.utf8)) }
        if r.method == "POST", r.path == "/api/login" { return passwordRequest(r) }
        if let gate = currentPassword, !gate.admits(r) { return .error(401, "Password needed") }
        if r.method == "POST", r.path == "/api/password" { return passwordRequest(r) }
        if r.method == "POST", r.path == "/api/signout" {
            var ok = Response.json(["ok": true]); ok.cookie = "comics=; Path=/; Max-Age=0"
            return ok
        }
        if r.method == "GET", r.path == "/api/settings" {
            return .json(["password": currentPassword != nil, "folders": library?.roots.map(\.url.lastPathComponent) ?? []])
        }
        guard let lib = library else { return r.path == "/api/status" ? .json(["noFolder": true]) : .error(503, "No comics folder chosen") }
        let path = r.query["path"] ?? ""
        switch (r.method, r.path) {
        case ("GET", "/api/status"):
            let s = lib.status()
            return .json(["total": s.total, "covered": s.covered, "unreadable": s.unreadable,
                          "offline": s.offline, "scanning": s.scanning])
        case ("GET", "/api/tree"):
            return .json(lib.allFolders().reduce(into: [String: Any]()) { $0[$1.path] = ["count": $1.count, "folders": $1.folders] })
        case ("GET", "/api/folder"):
            lib.scanIfStale()
            guard let f = lib.folder(path) else { return .error(404, "That folder is no longer there") }
            var out: [String: Any] = ["path": f.path, "folders": f.folders.compactMap { folder($0, lib) },
                                      "comics": f.comics.map { comic($0, lib) }]
            if let c = lib.continueReading(in: path) { out["continue"] = comic(c, lib) }
            return .json(out)
        case ("GET", "/api/search"):
            let s = lib.search(r.query["q"] ?? "", in: path)
            return .json(["folders": s.folders.compactMap { folder($0, lib) }, "comics": s.comics.prefix(600).map { comic($0, lib) },
                          "more": max(0, s.comics.count - 600)])
        case ("GET", "/cover"):
            guard let u = lib.cover(path), let d = try? Data(contentsOf: u) else { return .error(404, "No cover") }
            return Response(type: "image/jpeg", body: d, cache: true)
        case ("GET", "/api/comic"):
            return attempt {
                let b = try self.book(path, lib)
                var out = self.comic(path, lib)
                out["pages"] = b.pageCount
                if let n = lib.neighbour(of: path, by: 1) { out["next"] = self.comic(n, lib) }
                return .json(out)
            }
        case ("GET", "/page"):
            return attempt {
                let look = PageLook(rawValue: Int(r.query["look"] ?? "") ?? 0) ?? .original
                return try self.page(path, Int(r.query["n"] ?? "") ?? 0, lib, look)
            }
        case ("GET", "/api/panels"):
            return attempt {
                let img = try self.book(path, lib).image(at: Int(r.query["n"] ?? "") ?? 0, maxPixel: 1800)
                let dir: ReadingDirection = r.query["rtl"] == "1" ? .rightToLeft : .leftToRight
                return .json(PanelDetector.detect(in: img, direction: dir).map { [$0.x, $0.y, $0.w, $0.h] })
            }
        case ("POST", "/api/progress"):
            guard let b = body(r), let p = b["path"] as? String, let n = b["page"] as? Int, let t = b["pages"] as? Int else { return .error(400, "Bad request") }
            lib.setProgress(p, page: n, pages: t)
            return .json(["ok": true])
        case ("POST", "/api/mark"):
            guard let b = body(r), let p = b["path"] as? String, let read = b["read"] as? Bool else { return .error(400, "Bad request") }
            lib.mark(p, read: read)
            return .json(["ok": true])
        case ("POST", "/api/refresh"):
            lib.scan(retry: true)
            return .json(["ok": true])
        default:
            return .error(404, "Not found")
        }
    }

    private func body(_ r: Request) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] }

    private func attempt(_ f: () throws -> Response) -> Response {
        do { return try f() } catch { return .error(422, error.localizedDescription) }
    }

    private func version(_ path: String, _ lib: Library) -> String {
        lib.record(path).map { "\($0.size)-\(Int($0.mtime))" } ?? ""
    }

    private func folder(_ path: String, _ lib: Library) -> [String: Any]? {
        guard let f = lib.folder(path) else { return nil }
        var o: [String: Any] = ["path": path, "name": f.name, "count": f.count]
        if let c = f.cover { o["cover"] = c; o["v"] = version(c, lib) }
        return o
    }

    private func comic(_ path: String, _ lib: Library) -> [String: Any] {
        var o: [String: Any] = ["path": path, "name": (Library.name(path) as NSString).deletingPathExtension,
                                "v": version(path, lib)]
        if lib.record(path)?.unreadable == true { o["unreadable"] = true }
        if let p = lib.progress(of: path) { o["page"] = p.page; o["pages"] = p.pages; o["finished"] = p.finished }
        return o
    }

    private func book(_ path: String, _ lib: Library) throws -> ComicBook {
        guard let u = lib.fileURL(path) else { throw ComicError.io("That comic is no longer there") }
        let key = path + "|" + version(path, lib)
        lock.lock()
        if let i = open.firstIndex(where: { $0.key == key }) {
            let hit = open.remove(at: i)
            open.append(hit)
            lock.unlock()
            return hit.book
        }
        lock.unlock()
        let b = try ComicBook(url: u)
        lock.lock()
        defer { lock.unlock() }
        open.append((key, b))
        if open.count > 4 { open.removeFirst() }
        return b
    }

    private func page(_ path: String, _ n: Int, _ lib: Library, _ look: PageLook) throws -> Response {
        let b = try book(path, lib)
        guard n >= 0, n < b.pageCount else { return .error(404, "No such page") }
        if look != .original {
            let i = try b.image(at: n, maxPixel: 4000, look: look)
            guard let j = jpegData(i, maxPixel: nil, quality: 0.92) else { throw ComicError.corrupt("page \(n + 1)") }
            return Response(type: "image/jpeg", body: j, cache: true)
        }
        switch try b.provider.content(at: n) {
        case .data(let d):
            // Browsers show these as they are; anything else becomes a JPEG.
            let h = [UInt8](d.prefix(12))
            if h.starts(with: [0xFF, 0xD8, 0xFF]) { return Response(type: "image/jpeg", body: d, cache: true) }
            if h.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return Response(type: "image/png", body: d, cache: true) }
            if h.starts(with: Array("GIF8".utf8)) { return Response(type: "image/gif", body: d, cache: true) }
            if h.count == 12, Array(h[8...]) == Array("WEBP".utf8) { return Response(type: "image/webp", body: d, cache: true) }
            guard let i = decodeImage(data: d, maxPixel: 4000), let j = jpegData(i, maxPixel: nil, quality: 0.9) else {
                throw ComicError.corrupt("page \(n + 1) is damaged")
            }
            return Response(type: "image/jpeg", body: j, cache: true)
        case .image(let i):
            guard let j = jpegData(i, maxPixel: nil, quality: 0.9) else { throw ComicError.corrupt("page \(n + 1)") }
            return Response(type: "image/jpeg", body: j, cache: true)
        }
    }
}
