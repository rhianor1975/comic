import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

import ComicReaderCore

// paneldump — validate archive reading + panel detection without a GUI.
// Usage:
//   paneldump <comic> [page...]            # ASCII map + coords for the given pages (1-based)
//   paneldump <comic> --count              # page list only
//   paneldump <comic> --html out.html [n]  # HTML contact sheet with panel boxes overlaid

func fmt(_ v: Double) -> String { String(format: "%.3f", v) }

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}
if args.contains("--cameratest") {
    exit(SelfTest.cameraTests() ? 0 : 1)
}
guard let path = args.first else {
    print("usage: paneldump <comic> [page...] | --count | --html out.html")
    exit(2)
}
let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)

let t0 = Date()
let book: ComicBook
do {
    book = try ComicBook(url: url)
} catch {
    print("ERROR opening \(url.path): \(error.localizedDescription)")
    exit(1)
}
print("== \(book.displayName)  [\(book.provider is PdfProvider ? "pdf" : "raster")]  pages=\(book.pageCount)  open=\(String(format: "%.0fms", Date().timeIntervalSince(t0) * 1000))")

if args.contains("--count") {
    for i in 0..<book.pageCount { print(String(format: "%3d  %@", i + 1, book.pageName(at: i))) }
    exit(0)
}

if let hi = args.firstIndex(of: "--html"), hi + 1 < args.count {
    let outPath = args[hi + 1]
    let limit = (hi + 2 < args.count ? Int(args[hi + 2]) : nil) ?? min(book.pageCount, 6)
    var html = "<html><body style='background:#222;color:#eee;font-family:monospace'>"
    html += "<h2>\(book.displayName)</h2>"
    for i in 0..<min(limit, book.pageCount) {
        guard let img = try? book.image(at: i) else { continue }
        // Write page to a temp png for the browser to load.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("paneldump_\(i).png")
        if let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
        }
        let panels = PanelDetector.detect(in: img)
        let t = Date()
        _ = t
        html += "<div>page \(i + 1) — \(panels.count) panels — \(img.width)x\(img.height)</div>"
        html += "<div style='position:relative;display:inline-block;max-width:600px'>"
        html += "<img src='\(tmp.path)' style='width:600px;display:block'>"
        for (pi, p) in panels.enumerated() {
            let style = "position:absolute;border:2px solid rgba(0,255,0,.9);left:\(fmt(p.x * 100))%;top:\(fmt(p.y * 100))%;width:\(fmt(p.w * 100))%;height:\(fmt(p.h * 100))%;box-sizing:border-box"
            html += "<div style='\(style)'><span style='background:rgba(0,255,0,.85);color:#000;font-size:11px;padding:0 3px'>\(pi + 1)</span></div>"
        }
        html += "</div></div><hr>"
    }
    html += "</body></html>"
    try? html.write(toFile: outPath, atomically: true, encoding: .utf8)
    print("wrote \(outPath)")
    exit(0)
}

var pages: [Int] = []
var skipNext = false
for a in args.dropFirst() {
    if skipNext { skipNext = false; continue }
    if a == "--ascii" || a == "--cols" || a == "--html" { skipNext = true; continue }
    if a.hasPrefix("-") { continue }
    if let n = Int(a) { pages.append(n) }
}
let list = pages.isEmpty ? [1] : pages
for p in list {
    let idx = p - 1
    guard idx >= 0, idx < book.pageCount else {
        print("page \(p) out of range")
        continue
    }
    let t = Date()
    guard let img = try? book.image(at: idx, maxPixel: 1800) else {
        print("page \(p): FAILED to decode (\(book.pageName(at: idx)))")
        continue
    }
    let decodeMs = Date().timeIntervalSince(t) * 1000
    let t1 = Date()
    let panels = PanelDetector.detect(in: img)
    let detectMs = Date().timeIntervalSince(t1) * 1000
    print("\n-- page \(p): \(book.pageName(at: idx)) \(img.width)x\(img.height) decode=\(String(format: "%.0fms", decodeMs)) detect=\(String(format: "%.0fms", detectMs)) panels=\(panels.count)")
    let stats = PagePreview.inkStats(image: img)
    print(String(format: "   inkStats: white=%.3f dark=%.3f meanLum=%.0f", stats.whiteFraction, stats.darkFraction, stats.meanLum))
    if let ai = args.firstIndex(of: "--ascii") {
        var cols = 78
        if ai + 1 < args.count, let c = Int(args[ai + 1]) { cols = c }
        print("   --- page ascii \(cols) cols (dark ink = dense chars) ---")
        print(PagePreview.ascii(image: img, columns: cols))
        print("   --- detected panel map ---")
    }
    for (i, r) in panels.enumerated() {
        print(String(format: "  %2d  x=%@ y=%@ w=%@ h=%@  (px %4d,%4d %4dx%4d)",
                     i + 1, fmt(r.x), fmt(r.y), fmt(r.w), fmt(r.h),
                     Int(r.x * Double(img.width)), Int(r.y * Double(img.height)),
                     Int(r.w * Double(img.width)), Int(r.h * Double(img.height))))
    }
    print(PanelDebug.asciiMap(panels: panels))
}
