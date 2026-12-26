import ComicReaderCore
import CoreGraphics
import Foundation
import ImageIO

/// What we remember about one file. Thrown away when its size or date changes.
struct FileRecord: Codable {
    var size: Int64
    var mtime: Double
    var id: String?       // content fingerprint
    var pages: Int?
    var unreadable: Bool?
}

struct Progress: Codable {
    var page: Int
    var pages: Int
    var finished: Bool
    var at: Date
}

struct Folder {
    var path: String          // relative to the library root; "" is the root
    var name: String
    var folders: [String] = []
    var comics: [String] = []
    var count = 0             // comics here and below
    var cover: String?        // comic whose cover stands for the folder
}

/// The comics folders exactly as they are on disk. With one folder, its contents are the top level;
/// with several, each is a folder at the top, and the first part of every path is its name. The collection itself is only ever read.
final class Library {
    static let extensions: Set<String> = ["cbz", "zip", "cbr", "rar", "cb7", "7z", "pdf"]

    struct Root { var name: String; var url: URL }   // name is "" when it is the only one
    let roots: [Root]
    private let dataDir: URL
    private let coversDir: URL
    private let lock = NSRecursiveLock()

    private var files: [String: FileRecord] = [:]
    private var folders: [String: Folder] = ["": Folder(path: "", name: "Comics")]
    private var progress: [String: Progress] = [:]   // by fingerprint
    private var offline: Set<String> = []   // names of folders whose drive went away
    private var scanning = false
    private var lastScan = Date.distantPast
    private var stopped = false
    private var indexDirty = false

    init(folders urls: [URL], dataDir: URL) {
        var roots: [Root] = []
        for u in urls {
            var name = u.lastPathComponent, n = 2
            while roots.contains(where: { $0.name.lowercased() == name.lowercased() }) { name = "\(u.lastPathComponent) (\(n))"; n += 1 }
            roots.append(Root(name: urls.count == 1 ? "" : name, url: u))
        }
        self.roots = roots
        self.dataDir = dataDir
        coversDir = dataDir.appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true)
        for r in roots {
            for (p, rec) in Library.readJSON([String: FileRecord].self, indexURL(r)) ?? [:] { files[Library.join(r.name, p)] = rec }
        }
        progress = Library.readJSON([String: Progress].self, progressURL) ?? [:]
        folders = Library.buildFolders(files.keys, roots: roots.map(\.name))
    }

    func stop() { lock.withLock { stopped = true; saveIndex() } }

    // MARK: Files on disk

    // One index per library folder, so adding or removing a folder does not disturb the others.
    private func indexURL(_ root: Root) -> URL {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in root.url.path.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return dataDir.appendingPathComponent("index-\(String(h, radix: 16)).json")
    }
    private var progressURL: URL { dataDir.appendingPathComponent("progress.json") }

    private static func readJSON<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        if let v = try? JSONDecoder().decode(type, from: d) { return v }
        // Never overwrite something we could not read: set it aside.
        let aside = url.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))")
        try? FileManager.default.moveItem(at: url, to: aside)
        return nil
    }

    private func saveIndex() {
        guard indexDirty else { return }
        var saved = true
        for r in roots {
            let skip = r.name.isEmpty ? 0 : r.name.count + 1
            let mine = files.filter { Library.isInside($0.key, r.name) }
            let own = Dictionary(uniqueKeysWithValues: mine.map { (String($0.key.dropFirst(skip)), $0.value) })
            guard let d = try? JSONEncoder().encode(own), (try? d.write(to: indexURL(r), options: .atomic)) != nil else { saved = false; continue }
        }
        if saved { indexDirty = false }
    }

    private func saveProgress() {
        if let d = try? JSONEncoder().encode(progress) { try? d.write(to: progressURL, options: .atomic) }
    }

    // MARK: Scanning

    /// Walk the folder again. `retry` also gives unreadable files another chance.
    func scan(retry: Bool = false) {
        lock.lock()
        if scanning || stopped { lock.unlock(); return }
        scanning = true
        let old = files
        lock.unlock()

        var found: [String: FileRecord] = [:]
        var gone: Set<String> = []
        for r in roots {
            var mine: [String: FileRecord] = [:], ok = true
            walk(r.name, top: r.name, old: old, into: &mine, ok: &ok)
            let known = old.filter { Library.isInside($0.key, r.name) }
            // A share that went away looks empty; keep what we knew instead of forgetting it.
            if !ok || (mine.isEmpty && !known.isEmpty) { gone.insert(r.name); mine = known }
            found.merge(mine) { a, _ in a }
        }

        lock.lock()
        defer { lock.unlock() }
        scanning = false
        lastScan = Date()
        offline = gone
        if stopped || gone.count == roots.count { return }
        for (path, var rec) in found {
            if let known = files[path], known.size == rec.size, known.mtime == rec.mtime {
                rec = known
                if retry { rec.unreadable = nil }
                found[path] = rec
            }
        }
        files = found
        folders = Library.buildFolders(files.keys, roots: roots.map(\.name))
        indexDirty = true
        saveIndex()
    }

    func scanIfStale() {
        let stale = lock.withLock { Date().timeIntervalSince(lastScan) > 120 && !scanning }
        if stale { DispatchQueue.global(qos: .utility).async { self.scan() } }
    }

    private func walk(_ rel: String, top: String, old: [String: FileRecord], into out: inout [String: FileRecord], ok: inout Bool) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: url(rel), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else {
            if rel == top { ok = false; return }
            // One unreadable folder: keep what was known below it.
            for (p, r) in old where p.hasPrefix(rel + "/") { out[p] = r }
            return
        }
        for u in items {
            let path = Library.join(rel, u.lastPathComponent)
            guard let v = try? u.resourceValues(forKeys: keys) else {
                if let r = old[path] { out[path] = r }
                continue
            }
            if v.isDirectory == true {
                walk(path, top: top, old: old, into: &out, ok: &ok)
            } else if Library.extensions.contains(u.pathExtension.lowercased()) {
                out[path] = FileRecord(size: Int64(v.fileSize ?? 0),
                                       mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0)
            }
        }
    }

    static func finderOrder(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

    static func parent(_ path: String) -> String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }
    static func name(_ path: String) -> String {
        path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
    }

    static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    static func buildFolders<S: Sequence>(_ paths: S, roots: [String]) -> [String: Folder] where S.Element == String {
        var out = ["": Folder(path: "", name: "Comics")]
        func ensure(_ p: String) {
            if out[p] != nil { return }
            out[p] = Folder(path: p, name: name(p))
            let up = parent(p)
            ensure(up)
            out[up]!.folders.append(p)
        }
        roots.forEach(ensure)   // shown even while empty
        for f in paths {
            var p = parent(f)
            ensure(p)
            out[p]!.comics.append(f)
            out[p]!.count += 1
            while !p.isEmpty { p = parent(p); out[p]!.count += 1 }
        }
        for k in out.keys {
            out[k]!.folders.sort { finderOrder(name($0), name($1)) }
            out[k]!.comics.sort { finderOrder(name($0), name($1)) }
        }
        func cover(_ p: String) -> String? {
            if let c = out[p]!.comics.first { return c }
            for s in out[p]!.folders { if let c = cover(s) { return c } }
            return nil
        }
        for k in out.keys { out[k]!.cover = cover(k) }
        return out
    }

    // MARK: Lookup

    /// Only paths found by a scan are ever opened, so a request cannot reach outside the library.
    func fileURL(_ path: String) -> URL? { lock.withLock { files[path] != nil } ? url(path) : nil }
    private func root(of path: String) -> Root? { roots.first { $0.name == path || Library.isInside(path, $0.name) } }
    private func url(_ path: String) -> URL {
        guard let r = root(of: path) else { return URL(fileURLWithPath: "/dev/null") }
        let rel = r.name.isEmpty ? path : String(path.dropFirst(r.name.count + 1))
        return rel.isEmpty ? r.url : r.url.appendingPathComponent(rel)
    }

    func folder(_ path: String) -> Folder? { lock.withLock { folders[path] } }
    func allFolders() -> [Folder] { lock.withLock { Array(folders.values) } }
    func record(_ path: String) -> FileRecord? { lock.withLock { files[path] } }

    func progress(of path: String) -> Progress? {
        lock.withLock { files[path]?.id.flatMap { progress[$0] } }
    }

    struct Status { var total: Int; var covered: Int; var unreadable: Int; var offline: [String]; var scanning: Bool }
    func status() -> Status {
        lock.withLock {
            var c = 0, bad = 0
            for r in files.values { if r.unreadable == true { bad += 1 } else if r.pages != nil { c += 1 } }
            return Status(total: files.count, covered: c, unreadable: bad, offline: roots.filter { offline.contains($0.name) }.map(\.url.lastPathComponent), scanning: scanning)
        }
    }

    func neighbour(of path: String, by step: Int) -> String? {
        guard let list = folder(Library.parent(path))?.comics, let i = list.firstIndex(of: path),
              list.indices.contains(i + step) else { return nil }
        return list[i + step]
    }

    private static func isInside(_ path: String, _ folder: String) -> Bool {
        folder.isEmpty || path.hasPrefix(folder + "/")
    }

    /// The comic to carry on with here: the last one left half-read, or the next after the last finished.
    func continueReading(in folder: String) -> String? {
        lock.withLock {
            var recent: [(String, Progress)] = []
            for (p, r) in files where Library.isInside(p, folder) {
                if let id = r.id, let g = progress[id] { recent.append((p, g)) }
            }
            recent.sort { $0.1.at > $1.1.at }
            for (p, g) in recent {
                if !g.finished { if g.page > 0 { return p }; continue }
                var n = neighbour(of: p, by: 1)
                while let c = n, progress(of: c)?.finished == true { n = neighbour(of: c, by: 1) }
                if let n { return n }
            }
            return nil
        }
    }

    func search(_ query: String, in folder: String) -> (folders: [String], comics: [String]) {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let words = fold(query).split(separator: " ").map(String.init)
        if words.isEmpty { return ([], []) }
        let (fs, cs) = lock.withLock { (Array(folders.keys), Array(files.keys)) }
        func hits(_ list: [String]) -> [String] {
            list.filter { p in
                guard !p.isEmpty, Library.isInside(p, folder) else { return false }
                let n = fold(Library.name(p))
                return words.allSatisfy { n.contains($0) }
            }.sorted(by: Library.finderOrder)
        }
        return (hits(fs), hits(cs))
    }

    // MARK: Progress

    func setProgress(_ path: String, page: Int, pages: Int) {
        guard let id = identify(path), pages > 0 else { return }
        lock.withLock {
            let page = min(max(page, 0), pages - 1)
            let done = page == pages - 1 || progress[id]?.finished == true
            progress[id] = Progress(page: page, pages: pages, finished: done, at: Date())
            saveProgress()
        }
    }

    func mark(_ path: String, read: Bool) {
        guard let id = identify(path) else { return }
        lock.withLock {
            if read {
                let n = files[path]?.pages ?? 1
                progress[id] = Progress(page: n - 1, pages: n, finished: true, at: Date())
            } else {
                progress[id] = nil
            }
            saveProgress()
        }
    }

    private func identify(_ path: String) -> String? {
        if let id = record(path)?.id { return id }
        guard let u = fileURL(path), let id = Fingerprint.of(u) else { return nil }
        lock.withLock { files[path]?.id = id; indexDirty = true }
        return id
    }

    // MARK: Covers

    private let coverSlots = DispatchSemaphore(value: 3)
    private var waiting = 0

    private func coverURL(_ id: String) -> URL { coversDir.appendingPathComponent("\(id.prefix(2))/\(id).jpg") }

    /// The cover picture on this Mac, made from page one if it is not there yet.
    func cover(_ path: String, background: Bool = false) -> URL? {
        guard let rec = record(path), rec.unreadable != true, let src = fileURL(path) else { return nil }
        if let id = rec.id, rec.pages != nil {
            let u = coverURL(id)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        if !background { lock.withLock { waiting += 1 } }
        coverSlots.wait()
        defer {
            coverSlots.signal()
            if !background { lock.withLock { waiting -= 1 } }
        }
        return autoreleasepool { makeCover(path, src) }
    }

    private func makeCover(_ path: String, _ src: URL) -> URL? {
        let id = identify(path)
        do {
            guard let id else { throw ComicError.io("cannot read") }
            let out = coverURL(id)
            let book = try ComicBook(url: src)
            if !FileManager.default.fileExists(atPath: out.path) {
                // A damaged first page should not cost the comic its cover.
                var image: CGImage?
                for i in 0..<min(3, book.pageCount) where image == nil { image = try? book.image(at: i, maxPixel: 640) }
                guard let image else { throw ComicError.corrupt("no readable page") }
                try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard let jpeg = jpegData(image, maxPixel: 640, quality: 0.72) else { throw ComicError.io("cannot write cover") }
                try jpeg.write(to: out, options: .atomic)
            }
            lock.withLock { files[path]?.pages = book.pageCount; indexDirty = true }
            return out
        } catch {
            // Blame the file only if the collection itself is still there.
            if FileManager.default.isReadableFile(atPath: src.path),
               (try? FileManager.default.contentsOfDirectory(atPath: root(of: path)?.url.path ?? ""))?.isEmpty == false {
                lock.withLock { files[path]?.unreadable = true; indexDirty = true }
                FileHandle.standardError.write(Data("unreadable: \(path): \(error.localizedDescription)\n".utf8))
            }
            return nil
        }
    }

    /// Scan, then make every missing cover quietly, giving way to whatever is on screen.
    func startBackgroundWork() {
        for worker in 0..<2 {
            Thread.detachNewThread { [weak self] in
                Thread.current.qualityOfService = .utility
                if worker == 0 { self?.scan() }
                while true {
                    guard let self, !self.lock.withLock({ self.stopped }) else { return }
                    let todo = self.lock.withLock {
                        self.scanning ? [] : self.files.filter { f in
                            f.value.pages == nil && f.value.unreadable != true
                                && !self.offline.contains { Library.isInside(f.key, $0) } }
                            .keys.sorted(by: Library.finderOrder)
                    }
                    var n = 0
                    for (i, p) in todo.enumerated() where i % 2 == worker {
                        while self.lock.withLock({ self.waiting > 0 && !self.stopped }) { Thread.sleep(forTimeInterval: 0.1) }
                        if self.lock.withLock({ self.stopped }) { break }
                        if self.record(p)?.pages == nil { _ = self.cover(p, background: true) }
                        n += 1
                        if n % 50 == 0 { self.lock.withLock { self.saveIndex() } }
                    }
                    self.lock.withLock { self.saveIndex() }
                    Thread.sleep(forTimeInterval: 5)
                }
            }
        }
    }
}

func jpegData(_ image: CGImage, maxPixel: Int?, quality: Double) -> Data? {
    let d = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
    var o: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    if let maxPixel, max(image.width, image.height) > maxPixel { o[kCGImageDestinationImageMaxPixelSize] = maxPixel }
    CGImageDestinationAddImage(dest, image, o as CFDictionary)
    return CGImageDestinationFinalize(dest) ? d as Data : nil
}
