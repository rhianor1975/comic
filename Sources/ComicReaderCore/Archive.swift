import Compression
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public enum ComicError: Error, LocalizedError {
    case unsupported(String)
    case io(String)
    case corrupt(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "Unsupported comic: \(s)"
        case .io(let s): return "I/O error: \(s)"
        case .corrupt(let s): return "Corrupt archive: \(s)"
        case .empty: return "No pages found"
        }
    }
}

public enum PageContent {
    case data(Data)
    case image(CGImage)
}

/// Anything that can hand out page images in order.
public protocol PageProvider: AnyObject {
    var displayName: String { get }
    var pageCount: Int { get }
    func pageName(at index: Int) -> String
    func content(at index: Int) throws -> PageContent
    /// True when pages are plain images in the same order as `pageCount`.
    var isRaster: Bool { get }
}

extension PageProvider {
    public var isRaster: Bool { true }
}

// MARK: - Page-name ordering

/// Natural, case-insensitive sort that mirrors what humans (and CDisplay) expect.
public func naturalSortCompare(_ a: String, _ b: String) -> ComparisonResult {
    let ia = Array(a.lowercased().unicodeScalars)
    let ib = Array(b.lowercased().unicodeScalars)
    var i = 0, j = 0
    while i < ia.count, j < ib.count {
        let ca = ia[i], cb = ib[j]
        let da = ca.properties.numericType != nil, db = cb.properties.numericType != nil
        if da, db {
            var ni = i, nj = j
            while ni < ia.count, ia[ni].properties.numericType != nil { ni += 1 }
            while nj < ib.count, ib[nj].properties.numericType != nil { nj += 1 }
            let sa = String(String.UnicodeScalarView(ia[i..<ni])), sb = String(String.UnicodeScalarView(ib[j..<nj]))
            let va = Int(sa) ?? 0, vb = Int(sb) ?? 0
            if va != vb { return va < vb ? .orderedAscending : .orderedDescending }
            if (ni - i) != (nj - j) { return (ni - i) < (nj - j) ? .orderedAscending : .orderedDescending }
            i = ni; j = nj
            continue
        }
        if ca != cb {
            return ca < cb ? .orderedAscending : .orderedDescending
        }
        i += 1; j += 1
    }
    if i < ia.count { return .orderedDescending }
    if j < ib.count { return .orderedAscending }
    return .orderedSame
}

public func naturalSort(_ names: [String]) -> [String] {
    names.sorted { naturalSortCompare($0, $1) == .orderedAscending }
}

public let comicImageExtensions: Set<String> = [
    "jpg", "jpeg", "png", "gif", "bmp", "webp", "tif", "tiff", "avif", "heic", "heif", "jp2",
]

func isPageImageName(_ name: String) -> Bool {
    let base = (name as NSString).lastPathComponent
    if base.hasPrefix(".") { return false }
    let bad: Set<String> = [".ds_store", "thumbs.db", "desktop.ini"]
    if bad.contains(base.lowercased()) { return false }
    if name.contains("__MACOSX/") || name.hasPrefix("__MACOSX") { return false }
    let ext = (base as NSString).pathExtension.lowercased()
    return comicImageExtensions.contains(ext)
}

/// Decode image bytes to a CGImage, downsampling when `maxPixel` is given.
public func decodeImage(data: Data, maxPixel: Int?) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return decode(source: src, maxPixel: maxPixel)
}

public func decodeImage(url: URL, maxPixel: Int?) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return decode(source: src, maxPixel: maxPixel)
}

private func decode(source: CGImageSource, maxPixel: Int?) -> CGImage? {
    if var m = maxPixel, m > 0 {
        // A webtoon strip is limited by its width, or it would shrink to a blurred ribbon.
        if let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
           h > w * 3, w > 0 {
            m = min(h, max(m, min(16000, m * h / w * 2 / 3)))
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: m,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
            return img
        }
    }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

// MARK: - ZIP reader (pure Swift, uses Compression for raw inflate)

public final class ZipArchive {
    private let url: URL
    private let fileHandle: FileHandle
    private var entries: [String: Entry] = [:]
    private let queue = DispatchQueue(label: "comicreader.zip")

    private struct Entry {
        var name: String
        var method: UInt16
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64
    }

    public private(set) var names: [String] = []

    public init(url: URL) throws {
        self.url = url
        do {
            self.fileHandle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ComicError.io("cannot open \(url.lastPathComponent): \(error.localizedDescription)")
        }
        try parse()
    }

    deinit {
        try? fileHandle.close()
    }

    private func parse() throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize > 22 else { throw ComicError.corrupt("file too small") }

        // Locate End Of Central Directory record in the last 64KB + 22 bytes.
        let tailSize = UInt64(min(fileSize, 65557))
        let tailOffset = fileSize - tailSize
        try queue.sync {
            try fileHandle.seek(toOffset: tailOffset)
        }
        guard let tail = try queue.sync(execute: { try fileHandle.read(upToCount: Int(tailSize)) }) else {
            throw ComicError.corrupt("cannot read end of archive")
        }
        guard let eocd = tail.range(of: Data([0x50, 0x4b, 0x05, 0x06]), options: .backwards) else {
            throw ComicError.corrupt("no central directory (not a zip file)")
        }
        let base = eocd.lowerBound
        var reader = ByteReader(data: tail.subdata(in: base..<tail.count))

        reader.skip(4)
        reader.skip(2)  // disk number
        reader.skip(2)  // cd start disk
        reader.skip(2)  // entries on this disk
        let totalEntries = Int(reader.u16() ?? 0)
        let cdSize = UInt64(reader.u32() ?? 0)
        let cdOffset = UInt64(reader.u32() ?? 0)

        guard cdOffset + cdSize <= fileSize, Int(totalEntries) >= 0, totalEntries <= 200_000 else {
            throw ComicError.corrupt("bad central directory bounds")
        }
        try queue.sync { try fileHandle.seek(toOffset: cdOffset) }
        guard let cdData = try queue.sync(execute: { try fileHandle.read(upToCount: Int(cdSize)) }) else {
            throw ComicError.corrupt("cannot read central directory")
        }
        var cd = ByteReader(data: cdData)
        var count = 0
        while count < totalEntries, !cd.isAtEnd {
            guard let sig = cd.u32(), sig == 0x0201_4b50 else { break }
            cd.skip(4)  // version made by + needed
            let flags = cd.u16() ?? 0
            let method = cd.u16() ?? 0
            cd.skip(8)  // time/date + crc
            let compSize = UInt64(cd.u32() ?? 0)
            let uncompSize = UInt64(cd.u32() ?? 0)
            let nameLen = Int(cd.u16() ?? 0)
            let extraLen = Int(cd.u16() ?? 0)
            let commentLen = Int(cd.u16() ?? 0)
            cd.skip(8)  // disk start + internal/external attrs
            let localOffset = UInt64(cd.u32() ?? 0)
            guard let nameData = cd.bytes(nameLen) else { break }
            var name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            // Data-descriptor bit set means sizes come from the descriptor; we trust the
            // central directory sizes, which are authoritative.
            _ = flags
            cd.skip(extraLen)
            cd.skip(commentLen)
            if name.hasSuffix("/") || name.isEmpty {
                count += 1
                continue
            }
            // Windows-scanned archives sometimes use backslashes.
            name = name.replacingOccurrences(of: "\\", with: "/")
            entries[name] = Entry(
                name: name, method: method,
                compressedSize: compSize, uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            )
            names.append(name)
            count += 1
        }
        if entries.isEmpty { throw ComicError.corrupt("zip has no entries") }
    }

    public func extract(_ name: String) throws -> Data {
        guard let e = entries[name] else { throw ComicError.io("no such entry: \(name)") }
        // Seek and read as one step: pages are loaded from several threads through one file handle.
        func read(at offset: UInt64, count: Int) throws -> Data? {
            try queue.sync {
                try fileHandle.seek(toOffset: offset)
                return try fileHandle.read(upToCount: count)
            }
        }
        // Read local header to find where the data starts.
        guard let header = try read(at: e.localHeaderOffset, count: 30),
              header.count >= 30 else {
            throw ComicError.corrupt("short local header for \(name)")
        }
        var hr = ByteReader(data: header)
        let sig = hr.u32() ?? 0
        guard sig == 0x0403_4b50 else { throw ComicError.corrupt("bad local header sig") }
        hr.skip(22)
        let nameLen = Int(hr.u16() ?? 0)
        let extraLen = Int(hr.u16() ?? 0)
        let dataOffset = e.localHeaderOffset + 30 + UInt64(nameLen) + UInt64(extraLen)

        guard let raw = try read(at: dataOffset, count: Int(e.compressedSize)),
              raw.count == Int(e.compressedSize) else {
            throw ComicError.corrupt("short data for \(name)")
        }

        switch e.method {
        case 0:
            return raw
        case 8:
            return try inflate(raw, expectedSize: Int(e.uncompressedSize))
        default:
            throw ComicError.unsupported("zip compression method \(e.method)")
        }
    }

    private func inflate(_ input: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        var out = Data(count: expectedSize)
        let written = input.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
                guard let srcBase = src.bindMemory(to: UInt8.self).baseAddress,
                      let dstBase = dst.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return compression_decode_buffer(
                    dstBase, expectedSize,
                    srcBase, src.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        if written < 0 { throw ComicError.corrupt("inflate failed") }
        if written == 0 && expectedSize > 0 { throw ComicError.corrupt("inflate produced nothing") }
        return out.prefix(written)
    }
}

// MARK: - bsdtar-backed provider for RAR / 7z

public final class BsdtarProvider: PageProvider {
    public let url: URL
    public private(set) var pageNames: [String] = []
    /// Everything in the archive, in its own order.
    private(set) var entries: [String] = []
    private let tarPath: String
    private let lock = NSLock()
    /// Set once bsdtar has failed on this archive and unar has not.
    private var useUnar = false

    public var displayName: String { url.lastPathComponent }
    public var pageCount: Int { pageNames.count }

    public convenience init(url: URL) throws {
        try self.init(listing: url)
        if pageNames.isEmpty { throw ComicError.empty }
    }

    /// Opens the archive even if it has no pages.
    init(listing url: URL) throws {
        self.url = url
        guard let tar = BsdtarProvider.tool("bsdtar") else {
            throw ComicError.unsupported("bsdtar not found (needed for .rar/.7z)")
        }
        self.tarPath = tar
        let out = try run([tarPath, "-tf", url.path])
        entries = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        pageNames = naturalSort(entries.filter { isPageImageName($0) })
    }

    /// The packaged apps bring their own; bare command-line builds use what the Mac has.
    private static func tool(_ name: String) -> String? {
        [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)").path, "/usr/bin/\(name)", "/usr/local/bin/\(name)"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func pageName(at index: Int) -> String { pageNames[index] }

    public func content(at index: Int) throws -> PageContent {
        guard index >= 0, index < pageNames.count else { throw ComicError.io("page index out of range") }
        let data = try extract(pageNames[index])
        if data.isEmpty { throw ComicError.corrupt("empty extraction for \(pageNames[index])") }
        return .data(data)
    }

    /// One file out of the archive: returned, or written to `file` if given.
    @discardableResult
    func extract(_ name: String, to file: URL? = nil) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        var problem: Error?
        if !useUnar {
            do { return try run([tarPath, "-xOf", url.path, "--", BsdtarProvider.literalPattern(name)], to: file) } catch { problem = error }
        }
        // bsdtar does not know every kind of RAR (2.0, from before 2002). unar does; asked by position,
        // since the two may spell an accented name differently.
        if let unar = BsdtarProvider.tool("unar"), let i = entries.firstIndex(of: name) {
            if let d = try? run([unar, "-q", "-o", "-", "-i", url.path, String(i)], to: file), file != nil || !d.isEmpty {
                useUnar = true
                return d
            }
        }
        throw problem ?? ComicError.corrupt("cannot unpack \(name)")
    }

    /// bsdtar treats member names as glob patterns, so "[HQ] 01.jpg" would match nothing.
    public static func literalPattern(_ name: String) -> String {
        var out = ""
        for c in name {
            // A letter in an old Windows or DOS encoding: let it match any one character.
            if c == "\u{FFFD}" { out.append("?"); continue }
            if "[]*?\\".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    private func run(_ argv: [String], to file: URL? = nil) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: argv[0])
        p.arguments = Array(argv.dropFirst())
        // Apps started from Finder have no locale, and bsdtar then garbles accented page names.
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        p.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        var sink: FileHandle?
        if let file {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            sink = try FileHandle(forWritingTo: file)
        }
        defer { try? sink?.close() }
        p.standardInput = FileHandle.nullDevice   // never wait for a password
        if let sink { p.standardOutput = sink } else { p.standardOutput = outPipe }
        p.standardError = errPipe
        do { try p.run() } catch { throw ComicError.io("failed to run \(argv[0]): \(error.localizedDescription)") }
        // Read stdout fully before waiting (avoids pipe deadlock on large pages).
        let data = file == nil ? outPipe.fileHandleForReading.readDataToEndOfFile() : Data()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Part of a page is better than none, unless unar can do better; listing problems are not fatal either.
            if !data.isEmpty, argv.contains("-tf") || BsdtarProvider.tool("unar") == nil { return data }
            throw ComicError.corrupt("cannot unpack (\(p.terminationStatus)): \(msg)")
        }
        return data
    }
}

// MARK: - Comics packed inside another archive

/// A .rar holding a .cbr, or several: read as one comic, with the parts in natural order.
/// The parts are unpacked to a cache folder that goes away with this object.
final class PackedProvider: PageProvider {
    let displayName: String
    private let parts: [(name: String, pages: PageProvider)]
    private let index: [(part: Int, page: Int)]
    private let folder: URL

    var pageCount: Int { index.count }

    init(url: URL, depth: Int) throws {
        displayName = url.lastPathComponent
        let outer = try BsdtarProvider(listing: url)
        let inside = naturalSort(outer.entries.filter {
            comicFileExtensions.contains(($0 as NSString).pathExtension.lowercased())
                && !$0.hasPrefix("__MACOSX") && !($0 as NSString).lastPathComponent.hasPrefix("._")
        })
        if inside.isEmpty { throw ComicError.empty }
        folder = PackedProvider.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var parts: [(String, PageProvider)] = []
        for (n, name) in inside.enumerated() {
            let file = folder.appendingPathComponent("\(n).\((name as NSString).pathExtension.lowercased())")
            // Anything else in there, such as a packed document, is passed over.
            if (try? outer.extract(name, to: file)) != nil, let p = try? ComicBook.provider(for: file, depth: depth + 1) {
                parts.append((((name as NSString).lastPathComponent as NSString).deletingPathExtension, p))
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
        self.parts = parts
        index = parts.enumerated().flatMap { k, p in (0..<p.1.pageCount).map { (k, $0) } }
        if parts.isEmpty {
            try? FileManager.default.removeItem(at: folder)
            throw ComicError.empty
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func pageName(at i: Int) -> String { parts[index[i].part].name + "/" + parts[index[i].part].pages.pageName(at: index[i].page) }
    func content(at i: Int) throws -> PageContent {
        guard index.indices.contains(i) else { throw ComicError.io("page index out of range") }
        return try parts[index[i].part].pages.content(at: index[i].page)
    }

    /// One folder per running app; those left behind by a crash are cleared.
    private static let scratch: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ComicReader/unpacked")
        for old in (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [] {
            if let pid = Int32(old.lastPathComponent), kill(pid, 0) != 0 || pid == getpid() { try? FileManager.default.removeItem(at: old) }
        }
        return base.appendingPathComponent(String(getpid()), isDirectory: true)
    }()
}

// MARK: - Folder provider

public final class FolderProvider: PageProvider {
    public let url: URL
    public private(set) var pageNames: [String] = []
    public var displayName: String { url.lastPathComponent }
    public var pageCount: Int { pageNames.count }

    public init(url: URL) throws {
        self.url = url
        var files: [String] = []
        let fm = FileManager.default
        if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                 options: [.skipsHiddenFiles]) {
            for case let u as URL in e {
                let rel = u.path.replacingOccurrences(of: url.path + "/", with: "")
                if isPageImageName(rel) { files.append(rel) }
            }
        }
        pageNames = naturalSort(files)
        if pageNames.isEmpty { throw ComicError.empty }
    }

    public func pageName(at index: Int) -> String { pageNames[index] }

    public func content(at index: Int) throws -> PageContent {
        let u = url.appendingPathComponent(pageNames[index])
        guard let d = try? Data(contentsOf: u) else { throw ComicError.io("cannot read \(pageNames[index])") }
        return .data(d)
    }
}

// MARK: - Zip provider

public final class ZipProvider: PageProvider {
    private let archive: ZipArchive
    public let displayName: String
    public private(set) var pageNames: [String] = []
    public var pageCount: Int { pageNames.count }

    public init(url: URL) throws {
        self.archive = try ZipArchive(url: url)
        self.displayName = url.lastPathComponent
        pageNames = naturalSort(archive.names.filter { isPageImageName($0) })
        if pageNames.isEmpty { throw ComicError.empty }
    }

    public func pageName(at index: Int) -> String { pageNames[index] }

    public func content(at index: Int) throws -> PageContent {
        .data(try archive.extract(pageNames[index]))
    }
}

// MARK: - PDF provider (PDFKit)

public final class PdfProvider: PageProvider {
    private let doc: PDFDocument
    public let displayName: String
    public var pageCount: Int { doc.pageCount }
    public var isRaster: Bool { false }

    public init(url: URL) throws {
        guard let d = PDFDocument(url: url) else {
            throw ComicError.unsupported("PDF could not be parsed")
        }
        self.doc = d
        self.displayName = url.lastPathComponent
        if d.pageCount == 0 { throw ComicError.empty }
    }

    public func pageName(at index: Int) -> String { "Page \(index + 1)" }

    public func content(at index: Int) throws -> PageContent {
        guard let page = doc.page(at: index) else { throw ComicError.io("no PDF page \(index)") }
        // Render at up to ~2200px on the long edge for crisp panel zooming.
        let box = page.bounds(for: .mediaBox)
        let longEdge = max(box.width, box.height)
        let scale = longEdge > 0 ? min(max(2200 / longEdge, 1.0), 4.0) : 2.0
        let w = Int(box.width * scale), h = Int(box.height * scale)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ComicError.io("cannot allocate PDF render context")
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        guard let img = ctx.makeImage() else { throw ComicError.io("PDF render failed") }
        return .image(img)
    }
}

// MARK: - Book

/// A comic opened from disk: page list + decoded-image access with an LRU cache.
public final class ComicBook {
    public let url: URL
    public let provider: PageProvider
    public var pageCount: Int { provider.pageCount }
    public var displayName: String { provider.displayName }

    private let cache = NSCache<NSNumber, CGImageBox>()
    /// Decoded-at-display-size cache, keyed by "index|maxPixel".
    private let displayCache = NSCache<NSString, CGImageBox>()

    /// Page index 0-based; the "page-1" cover is index 0.
    public init(url: URL) throws {
        self.url = url
        provider = try ComicBook.provider(for: url)
        cache.countLimit = 12
        cache.totalCostLimit = 600 * 1024 * 1024
        displayCache.countLimit = 14
        displayCache.totalCostLimit = 700 * 1024 * 1024
    }

    /// `depth` counts archives inside archives.
    static func provider(for url: URL, depth: Int = 0) throws -> PageProvider {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw ComicError.io("not found: \(url.path)") }
        if isDir.boolValue { return try FolderProvider(url: url) }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { return try PdfProvider(url: url) }
        // Plenty of .cbz files are really RARs with the wrong extension.
        if !["cbr", "rar", "cb7", "7z"].contains(ext), let zip = try? ZipProvider(url: url) { return zip }
        do {
            return try BsdtarProvider(url: url)
        } catch ComicError.empty where depth < 3 {
            return try PackedProvider(url: url, depth: depth)
        }
    }

    public func pageName(at index: Int) -> String { provider.pageName(at: index) }

    /// Decode a page. `maxPixel` limits the long edge of the decoded image.
    public func image(at index: Int, maxPixel: Int? = nil) throws -> CGImage {
        guard index >= 0, index < pageCount else { throw ComicError.io("page \(index) out of range") }
        if let maxPixel {
            let dkey = "\(index)|\(maxPixel)" as NSString
            if let cached = displayCache.object(forKey: dkey) { return cached.image }
        } else if let cached = cache.object(forKey: NSNumber(value: index)) {
            return cached.image
        }
        let content = try provider.content(at: index)
        let img: CGImage?
        switch content {
        case .data(let d):
            img = decodeImage(data: d, maxPixel: maxPixel)
        case .image(let i):
            img = i
        }
        guard let out = img else { throw ComicError.corrupt("cannot decode page \(index + 1)") }
        let cost = out.width * out.height * 4
        if let maxPixel {
            displayCache.setObject(CGImageBox(out), forKey: "\(index)|\(maxPixel)" as NSString, cost: cost)
        } else {
            cache.setObject(CGImageBox(out), forKey: NSNumber(value: index), cost: cost)
        }
        return out
    }

    /// A page as shown with a look applied. Kept in the same cache as plain pages.
    public func image(at index: Int, maxPixel: Int, look: PageLook) throws -> CGImage {
        if look == .original { return try image(at: index, maxPixel: maxPixel) }
        let key = "\(index)|\(maxPixel)|\(look.rawValue)" as NSString
        if let cached = displayCache.object(forKey: key) { return cached.image }
        let out = look.apply(to: try image(at: index, maxPixel: maxPixel))
        displayCache.setObject(CGImageBox(out), forKey: key, cost: out.width * out.height * 4)
        return out
    }

    public func isDisplayCached(at index: Int, maxPixel: Int, look: PageLook) -> Bool {
        look == .original ? isDisplayCached(at: index, maxPixel: maxPixel)
            : displayCache.object(forKey: "\(index)|\(maxPixel)|\(look.rawValue)" as NSString) != nil
    }

    /// Is this page already decoded for display? Used to decide fast vs async paths.
    public func isDisplayCached(at index: Int, maxPixel: Int) -> Bool {
        displayCache.object(forKey: "\(index)|\(maxPixel)" as NSString) != nil
    }

    /// Cheap page-count/size probe used to decide spread layouts without decoding everything.
    public func pagePixelSize(at index: Int) throws -> CGSize {
        let content = try provider.content(at: index)
        switch content {
        case .data(let d):
            guard let src = CGImageSourceCreateWithData(d as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else {
                return .zero
            }
            return CGSize(width: w, height: h)
        case .image(let i):
            return CGSize(width: i.width, height: i.height)
        }
    }
}

final class CGImageBox {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

// MARK: - Byte reader helper

struct ByteReader {
    let data: Data
    var pos: Int = 0

    init(data: Data) { self.data = data }

    var isAtEnd: Bool { pos >= data.count }

    mutating func skip(_ n: Int) { pos += n }

    mutating func u16() -> UInt16? {
        guard pos + 2 <= data.count else { return nil }
        let v = UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
        pos += 2
        return v
    }

    mutating func u32() -> UInt32? {
        guard pos + 4 <= data.count else { return nil }
        var v: UInt32 = 0
        for k in 0..<4 { v |= UInt32(data[pos + k]) << (8 * UInt32(k)) }
        pos += 4
        return v
    }

    mutating func bytes(_ n: Int) -> Data? {
        guard n >= 0, pos + n <= data.count else { return nil }
        let d = data.subdata(in: pos..<(pos + n))
        pos += n
        return d
    }
}
