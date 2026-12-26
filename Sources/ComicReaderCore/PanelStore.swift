import CoreGraphics
import Foundation

/// Per-book persistent state: hand-edited panels, last page, reading direction.
public struct BookState: Codable {
    public var url: String = ""
    public var panels: [String: [PanelRect]] = [:]  // page index (as string) -> panels
    public var lastPage: Int = 0
    public var direction: ReadingDirection = .leftToRight
    /// Set when the user edited panels by hand, so auto-detection never overwrites them.
    public var editedPages: Set<Int> = []

    public init() {}
}

/// Reads/writes BookState JSON files in Application Support.
public final class PanelStore {
    public static let shared = PanelStore()

    private let root: URL
    private let lock = NSLock()

    public init(root: URL? = nil) {
        if let root {
            self.root = root
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.root = base.appendingPathComponent("ComicReader/books", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    /// Key from the file's contents, so the saved page and panels follow a moved or renamed comic.
    public static func key(for url: URL) -> String {
        Fingerprint.of(url) ?? legacyKey(for: url)
    }

    /// The original key (path + size + mtime): still used for image folders, and to find old saves.
    static func legacyKey(for url: URL) -> String {
        var sig = url.standardizedFileURL.path
        if let a = try? FileManager.default.attributesOfItem(atPath: url.path) {
            if let s = a[.size] as? NSNumber { sig += "|\(s.int64Value)" }
            if let m = a[.modificationDate] as? Date { sig += "|\(Int(m.timeIntervalSince1970))" }
        }
        // FNV-1a 64-bit, stable across launches (unlike Swift's Hasher).
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in sig.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16)
    }

    private func fileURL(for key: String) -> URL {
        root.appendingPathComponent("\(key).json")
    }

    public func load(forBook url: URL) -> BookState {
        lock.lock()
        defer { lock.unlock() }
        let k = PanelStore.key(for: url)
        let data = (try? Data(contentsOf: fileURL(for: k)))
            ?? (try? Data(contentsOf: fileURL(for: PanelStore.legacyKey(for: url))))
        guard let d = data,
              let s = try? JSONDecoder().decode(BookState.self, from: d) else {
            var s = BookState()
            s.url = url.path
            return s
        }
        return s
    }

    public func save(_ state: BookState, forBook url: URL) {
        save(state, key: PanelStore.key(for: url))
    }

    /// Save under a key worked out when the book was opened (avoids re-reading the file per page).
    public func save(_ state: BookState, key k: String) {
        lock.lock()
        defer { lock.unlock() }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(state) {
            try? d.write(to: fileURL(for: k), options: .atomic)
        }
    }
}
