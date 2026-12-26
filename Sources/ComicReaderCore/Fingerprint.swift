import CryptoKit
import Foundation

/// Identifies a comic by its contents rather than its location.
public enum Fingerprint {
    /// Size plus the first and last 64 KB: cheap over a network share, and a RAR or ZIP keeps
    /// its page names and checksums there. Nil for folders and unreadable files.
    public static func of(_ url: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
              let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let chunk = 65_536
        guard let size = try? h.seekToEnd(), size > 0 else { return nil }
        var hash = SHA256()
        hash.update(data: Data("\(size)|".utf8))
        do {
            try h.seek(toOffset: 0)
            hash.update(data: try h.read(upToCount: chunk) ?? Data())
            if size > UInt64(chunk) {
                try h.seek(toOffset: max(UInt64(chunk), size - UInt64(chunk)))
                hash.update(data: try h.read(upToCount: chunk) ?? Data())
            }
        } catch { return nil }
        return hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
