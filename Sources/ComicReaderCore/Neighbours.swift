import Foundation

public let comicFileExtensions: Set<String> = ["cbz", "zip", "cbr", "rar", "cb7", "7z", "pdf"]

/// The comics before and after this one in its folder, in natural order (2 before 10).
/// For a folder of images, its neighbours are the folders beside it.
public func neighbours(of url: URL) -> (previous: URL?, next: URL?) {
    func isFolder(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    let folder = url.deletingLastPathComponent(), wantFolders = isFolder(url)
    let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles])) ?? []
    let comics = all.filter { u in
        guard !u.lastPathComponent.hasPrefix("._") else { return false }
        return wantFolders ? isFolder(u) : comicFileExtensions.contains(u.pathExtension.lowercased()) && !isFolder(u)
    }.sorted { naturalSortCompare($0.lastPathComponent, $1.lastPathComponent) == .orderedAscending }
    // Names from a share may be spelled with composed or separate accents; Swift compares them as equal.
    guard let i = comics.firstIndex(where: { $0.lastPathComponent == url.lastPathComponent }) else { return (nil, nil) }
    return (i > 0 ? comics[i - 1] : nil, i + 1 < comics.count ? comics[i + 1] : nil)
}
