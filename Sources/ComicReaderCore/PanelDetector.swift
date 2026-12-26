import CoreGraphics
import Foundation

/// Finds panels by looking for gutters.
///
/// 1. The paper colour is read from the page edge, and only paper that joins up with that edge
///    counts as gutter. White balloons, captions and pale art inside a panel do not join up.
/// 2. The page is split along its clearest gutter line, and each half is split again until none
///    is left. A line may lean, and art or lettering may cross it, as long as there is artwork
///    close along both sides.
/// 3. Black that joins up with the page edge is treated the same way, for pages on black.
/// 4. On pages without light paper the art is often as black as the gutter, so straight edges count
///    too: art that begins abruptly along both sides of a black line, or a long line where the
///    picture changes, for panels that touch.
///
/// Chosen by comparing methods on 106 hand-marked pages from real scans, 37 of them dark, so change
/// the numbers below only with a comparison like that.
public enum PanelDetector {
    private static let analysisWidth = 600
    private static let paperTolerance = 45, blackTolerance = 30, whiteTolerance = 55
    private static let leans = [0, 0.006, -0.006, 0.012, -0.012, 0.02, -0.02, 0.04, -0.04, 0.08, -0.08, 0.14, -0.14]
    /// How far from a gutter line, in analysis pixels, artwork must begin.
    private static let reach = 12
    private static let minSide = 0.055
    /// A black line on a light page is often just a caption frame, so its pieces must be larger.
    private static let minSideBlackOnLight = 0.12
    private static let minSideOnDark = 0.11
    /// A line where the picture changes must run this far across the page; shorter ones are mostly art.
    private static let minEdgeLength = 0.3
    /// Running heads and page numbers are looked for within this much of the top and bottom.
    private static let marginStrip = 0.08

    /// Detect panels on a page image. Returned rects are in normalized top-left origin coordinates,
    /// sorted in reading order (left-to-right, top-to-bottom).
    public static func detect(in image: CGImage, direction: ReadingDirection = .leftToRight) -> [PanelRect] {
        guard let page = Page(image, width: analysisWidth) else { return [] }
        var finder = Finder(page: page)
        return readingOrder(finder.run(), direction: direction)
    }

    // MARK: - Page colours

    private struct Page {
        let w: Int, h: Int
        let rgb: [UInt8]   // 4 bytes a pixel

        init?(_ image: CGImage, width: Int) {
            guard image.width > 0, image.height > 0 else { return nil }
            let w = max(16, min(width, image.width))
            let h = max(16, Int(Double(w) * Double(image.height) / Double(image.width)))
            var buf = [UInt8](repeating: 255, count: w * h * 4)
            let ok = buf.withUnsafeMutableBytes { p -> Bool in
                guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                let all = CGRect(x: 0, y: 0, width: w, height: h)
                ctx.interpolationQuality = .high
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(all)
                ctx.draw(image, in: all)
                return true
            }
            guard ok else { return nil }
            (self.w, self.h, rgb) = (w, h, buf)
        }

        typealias Tone = (r: Int, g: Int, b: Int)

        private func isNear(_ i: Int, _ t: Tone, _ tolerance: Int) -> Bool {
            abs(Int(rgb[i * 4]) - t.r) < tolerance && abs(Int(rgb[i * 4 + 1]) - t.g) < tolerance
                && abs(Int(rgb[i * 4 + 2]) - t.b) < tolerance
        }

        /// The commonest colour around the page edge, when it is light and covers a good part of it.
        func paper() -> Tone? {
            let m = max(2, w / 50)
            var edge: [Int] = []
            for y in 0..<h { for x in 0..<w where x < m || x >= w - m || y < m || y >= h - m { edge.append(y * w + x) } }
            var bins = [Int](repeating: 0, count: 4096)
            for i in edge { bins[Int(rgb[i * 4]) / 16 * 256 + Int(rgb[i * 4 + 1]) / 16 * 16 + Int(rgb[i * 4 + 2]) / 16] += 1 }
            let top = bins.indices.max { bins[$0] < bins[$1] }!
            let centre: Tone = (top / 256 * 16 + 8, top / 16 % 16 * 16 + 8, top % 16 * 16 + 8)
            var sum: Tone = (0, 0, 0), n = 0
            for i in edge where isNear(i, centre, 24) {
                sum.r += Int(rgb[i * 4]); sum.g += Int(rgb[i * 4 + 1]); sum.b += Int(rgb[i * 4 + 2]); n += 1
            }
            guard n * 4 > edge.count else { return nil }
            let tone: Tone = (sum.r / n, sum.g / n, sum.b / n)
            return tone.r + tone.g + tone.b > 330 ? tone : nil
        }

        /// 1 where the page has this colour; with `joined`, only where it connects to the page edge.
        func mask(_ tone: Tone, _ tolerance: Int, joined: Bool) -> [UInt8] {
            var all = [UInt8](repeating: 0, count: w * h)
            for i in 0..<w * h where isNear(i, tone, tolerance) { all[i] = 1 }
            if !joined { return all }
            var out = [UInt8](repeating: 0, count: w * h), stack: [Int] = []
            func visit(_ i: Int) { if all[i] == 1, out[i] == 0 { out[i] = 1; stack.append(i) } }
            for x in 0..<w { visit(x); visit((h - 1) * w + x) }
            for y in 0..<h { visit(y * w); visit(y * w + w - 1) }
            while let i = stack.popLast() {
                let x = i % w
                if x > 0 { visit(i - 1) }
                if x < w - 1 { visit(i + 1) }
                if i >= w { visit(i - w) }
                if i < w * (h - 1) { visit(i + w) }
            }
            return out
        }
    }

    // MARK: - Splitting

    /// A straight edge: position where the other axis is 0, and how much it leans.
    private struct Line {
        var at: Double, lean: Double
        func value(_ t: Double) -> Double { at + lean * t }
    }

    private struct Region { var top: Line, bottom: Line, left: Line, right: Line }

    private struct Gutter {
        enum Kind { case paper, black, edge }

        let rows: [UInt8], columns: [UInt8]   // the same mask stored both ways round, so either scan is fast
        let kind: Kind
        var isBlack: Bool { kind == .black }

        init(mask: [UInt8], w: Int, h: Int, kind: Kind) {
            rows = mask
            var t = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w { t[x * h + y] = mask[y * w + x] } }
            columns = t
            self.kind = kind
        }

        /// Where the picture changes abruptly: from above to below in `rows`, left to right in `columns`.
        init(edgesOf page: Page) {
            let w = page.w, h = page.h
            var across = [UInt8](repeating: 0, count: w * h), down = across
            page.rgb.withUnsafeBufferPointer { p in
                func differ(_ a: Int, _ b: Int) -> Bool {
                    for c in 0..<3 where abs(Int(p[a * 4 + c]) - Int(p[b * 4 + c])) > 40 { return true }
                    return false
                }
                for y in 1..<h - 1 {
                    for x in 1..<w - 1 {
                        let i = y * w + x
                        // Or a thin line unlike both its sides.
                        if differ(i - w, i + w) || (differ(i, i - w) && differ(i, i + w)) { across[i] = 1 }
                        if differ(i - 1, i + 1) || (differ(i, i - 1) && differ(i, i + 1)) { down[x * h + y] = 1 }
                    }
                }
            }
            (rows, columns, kind) = (across, down, .edge)
        }
    }

    private struct Finder {
        let w: Int, h: Int
        let gutters: [Gutter]
        let lightPage: Bool
        var panels: [PanelRect] = []

        init(page: Page) {
            (w, h) = (page.w, page.h)
            let paper = page.paper()
            lightPage = paper != nil
            let light = paper.map { page.mask($0, paperTolerance, joined: true) }
                ?? page.mask((250, 250, 250), whiteTolerance, joined: false)
            let solid = [Gutter(mask: light, w: w, h: h, kind: .paper),
                         Gutter(mask: page.mask((8, 8, 8), blackTolerance, joined: true), w: w, h: h, kind: .black)]
            gutters = lightPage ? solid : solid + [Gutter(edgesOf: page)]
        }

        mutating func run() -> [PanelRect] {
            let all = Region(top: Line(at: 0, lean: 0), bottom: Line(at: Double(h - 1), lean: 0),
                             left: Line(at: 0, lean: 0), right: Line(at: Double(w - 1), lean: 0))
            split(withoutMargins(trim(all)), depth: 0)
            return panels
        }

        /// How much of a line across the region lies on gutter, 0...1.
        private func clear(_ g: Gutter, _ line: Line, across: Bool, _ r: Region) -> Double {
            let length = across ? w : h, limit = across ? h : w
            let (from, to) = across ? (r.left, r.right) : (r.top, r.bottom)
            let middle = line.value(Double(length) / 2)
            let a = max(0, Int(from.value(middle).rounded(.up))), b = min(length - 1, Int(to.value(middle)))
            if b <= a { return 0 }
            // Fixed point: this runs millions of times a page.
            var pos = Int((line.value(Double(a)) + 0.5) * 65536)
            let step = Int(line.lean * 65536)
            var n = 0, hits = 0
            (across ? g.rows : g.columns).withUnsafeBufferPointer { m in
                if step == 0 {
                    let p = pos >> 16
                    if p < 0 || p >= limit { return }
                    var sum = 0
                    for t in (p * length + a)...(p * length + b) { sum &+= Int(m[t]) }
                    (n, hits) = (b - a + 1, sum)
                    return
                }
                // Every other pixel is plenty for a leaning line.
                for t in stride(from: a, through: b, by: 2) {
                    let p = pos >> 16
                    if p >= 0, p < limit { n &+= 1; hits &+= Int(m[p &* length &+ t]) }
                    pos &+= step &* 2
                }
            }
            return n == 0 ? 0 : Double(hits) / Double(n)
        }

        /// Extent of the region, measured through its middle: top and bottom, or left and right.
        private func extent(_ r: Region, across: Bool) -> (Double, Double) {
            let (a, b, s, e, half) = across
                ? (r.top, r.bottom, r.left, r.right, Double(h) / 2)
                : (r.left, r.right, r.top, r.bottom, Double(w) / 2)
            let middle = (s.value(half) + e.value(half)) / 2
            return (a.value(middle), b.value(middle))
        }

        private func middle(_ r: Region, across: Bool) -> Double {
            let (a, b) = extent(r, across: !across)
            return (a + b) / 2
        }

        /// Pull the edges in past any plain gutter.
        private func trim(_ region: Region) -> Region {
            var r = region
            for _ in 0..<2 {
                for across in [true, false] {
                    let (a, b) = extent(r, across: across), c = middle(r, across: across)
                    let (first, last) = across ? (r.top.lean, r.bottom.lean) : (r.left.lean, r.right.lean)
                    func plain(_ at: Double, _ lean: Double) -> Bool {
                        gutters.contains { $0.kind != .edge && clear($0, Line(at: at - lean * c, lean: lean), across: across, r) > 0.97 }
                    }
                    var lo = a, hi = b
                    while lo < b - 4, plain(lo, first) { lo += 1 }
                    while hi > lo + 4, plain(hi, last) { hi -= 1 }
                    if across { r.top.at += lo - a; r.bottom.at += hi - b } else { r.left.at += lo - a; r.right.at += hi - b }
                }
            }
            return r
        }

        /// Drop a running head or page number: a thin strip cut off by a completely clear line.
        private func withoutMargins(_ region: Region) -> Region {
            var r = region
            let (a, b) = extent(r, across: true), strip = marginStrip * Double(h)
            func empty(_ y: Double) -> Bool { clear(gutters[0], Line(at: y, lean: 0), across: true, r) > 0.985 }
            if let y = stride(from: a + strip, to: a + 3, by: -1).first(where: empty) { r.top.at = y }
            if let y = stride(from: b - strip, to: b - 3, by: 1).first(where: empty) { r.bottom.at = y }
            return r
        }

        /// How abruptly art begins on both sides of a black line. 0 when it does not on either.
        private func straightEdges(_ f: [Double], at i: Int) -> Double {
            var a = i, b = i   // the sides of the black band this line is in
            while a > 0, f[a - 1] >= f[i] - 0.04 { a -= 1 }
            while b < f.count - 1, f[b + 1] >= f[i] - 0.04 { b += 1 }
            var before = 1.0, after = 1.0
            for d in 1...3 { before = min(before, f[max(0, a - d)]); after = min(after, f[min(f.count - 1, b + d)]) }
            let (above, below) = (f[a] - before, f[b] - after)
            return above >= 0.1 && below >= 0.1 && above + below >= 0.8 ? (above + below) / 2 : 0
        }

        /// The clearest gutter through the region, if there is one.
        private func bestCut(_ r: Region) -> (across: Bool, line: Line)? {
            var best: (score: Double, across: Bool, line: Line)?
            for across in [true, false] {
                let (lo, hi) = extent(r, across: across), size = Double(across ? h : w), c = middle(r, across: across)
                if hi - lo < minSide * size * 2 { continue }
                let n = Int(hi - lo) + 1
                for lean in leans {
                    // Leaning lines are only worth trying when no upright one is convincing.
                    if lean != 0, let b = best, b.score > 1.1 { break }
                    for g in gutters {
                        let odd = g.isBlack && lightPage
                        let need = (odd ? minSideBlackOnLight : lightPage || g.kind == .paper ? minSide
                            : g.isBlack ? minSideOnDark : 0.12) * size
                        if g.kind == .edge {
                            let (from, to) = extent(r, across: !across)
                            if to - from < minEdgeLength * Double(across ? w : h) { continue }
                        }
                        let f = (0..<n).map { clear(g, Line(at: lo + Double($0) - lean * c, lean: lean), across: across, r) }
                        var start = Array(0..<n), end = start   // the run of clear lines each one belongs to
                        for i in 1..<n where f[i] >= 0.97 && f[i - 1] >= 0.97 { start[i] = start[i - 1] }
                        for i in (0..<n - 1).reversed() where f[i] >= 0.97 && f[i + 1] >= 0.97 { end[i] = end[i + 1] }
                        for i in 0..<n where Double(i) >= need && Double(n - i) >= need && f[i] >= 0.4 {
                            var before = 1.0, after = 1.0
                            // Measure from the sides of the gutter, not its middle: some are very wide.
                            for d in 1...reach { before = min(before, f[max(0, start[i] - d)]); after = min(after, f[min(n - 1, end[i] + d)]) }
                            let art = 1 - max(before, after)   // artwork close along both sides
                            var edges = 0.0
                            let good: Bool
                            switch g.kind {
                            case .paper:
                                good = (f[i] >= 0.97 && art >= 0.45) || (f[i] >= 0.9 && art >= 0.62) || art >= 0.9
                            case .black:
                                if !lightPage, f[i] >= 0.9 { edges = straightEdges(f, at: i) }
                                good = edges > 0 || (f[i] >= 0.9 && art >= (lightPage ? 0.62 : 0.6))
                            case .edge:
                                good = f[i] >= 0.75 && art >= 0.4
                            }
                            guard good else { continue }
                            let score = f[i] + 0.35 * max(art, edges) - (g.kind == .edge ? 0.3 : odd ? 0.1 : 0) - 0.4 * abs(lean)
                            if score > (best?.score ?? 0) {
                                best = (score, across, Line(at: lo + Double(i) - lean * c, lean: lean))
                            }
                        }
                    }
                }
            }
            return best.map { ($0.across, $0.line) }
        }

        private mutating func split(_ region: Region, depth: Int) {
            let r = trim(region)
            guard depth < 14, let cut = bestCut(r) else { return add(r) }
            var first = r, second = r
            if cut.across { first.bottom = cut.line; second.top = cut.line } else { first.right = cut.line; second.left = cut.line }
            split(first, depth: depth + 1)
            split(second, depth: depth + 1)
        }

        private mutating func add(_ r: Region) {
            var xs: [Double] = [], ys: [Double] = []
            for e in [r.top, r.bottom] {
                for s in [r.left, r.right] {
                    let y = (e.at + e.lean * s.at) / (1 - e.lean * s.lean)
                    ys.append(min(Double(h), max(0, y)) / Double(h))
                    xs.append(min(Double(w), max(0, s.value(y))) / Double(w))
                }
            }
            let p = PanelRect(x: xs.min()!, y: ys.min()!, w: xs.max()! - xs.min()!, h: ys.max()! - ys.min()!)
            if p.w > 0.05, p.h > 0.04, p.area > 0.01 { panels.append(p) }
        }
    }

    // MARK: - Reading order

    /// Sort panels the way a page is read: split it into rows, each row into columns (from the right
    /// for manga), each column into rows again, and so on.
    public static func readingOrder(_ rects: [PanelRect], direction: ReadingDirection = .leftToRight) -> [PanelRect] {
        guard rects.count > 1 else { return rects }
        let rows = split(rects, from: { $0.y }, to: { $0.maxY })
        if rows.count > 1 { return rows.flatMap { readingOrder($0, direction: direction) } }
        var columns = split(rects, from: { $0.x }, to: { $0.maxX })
        if direction == .rightToLeft { columns.reverse() }
        if columns.count > 1 { return columns.flatMap { readingOrder($0, direction: direction) } }
        // Interlocked: start with the panel nearest the corner where reading begins.
        func distance(_ p: PanelRect) -> Double { p.y + 0.5 * (direction == .leftToRight ? p.x : 1 - p.maxX) }
        let first = rects.indices.min { distance(rects[$0]) < distance(rects[$1]) }!
        var rest = rects
        let head = rest.remove(at: first)
        return [head] + readingOrder(rest, direction: direction)
    }

    /// Groups that follow one another along an axis. Slanted panels may overlap a little.
    private static func split(_ rects: [PanelRect], from: (PanelRect) -> Double, to: (PanelRect) -> Double) -> [[PanelRect]] {
        let sorted = rects.sorted { from($0) + to($0) < from($1) + to($1) }
        var groups = [[sorted[0]]]
        for (k, r) in sorted.enumerated().dropFirst() {
            // A cut is fine here if everything before it ends about where everything after begins.
            let clear = sorted[..<k].allSatisfy { a in
                sorted[k...].allSatisfy { b in
                    to(a) - from(b) <= 0.25 * min(to(a) - from(a), to(b) - from(b))
                }
            }
            if clear { groups.append([r]) } else { groups[groups.count - 1].append(r) }
        }
        return groups
    }
}

// MARK: - Debug helpers (text-space, no image viewing required)

public enum PanelDebug {
    /// ASCII layout map of the pages' panels, great for eyeballing detection without a GUI.
    public static func asciiMap(panels: [PanelRect], columns: Int = 60, rows: Int = 30) -> String {
        var grid = [[Character]](repeating: [Character](repeating: "·", count: columns), count: rows)
        let glyphs = Array("123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        for (i, p) in panels.enumerated() {
            let g = glyphs[i % glyphs.count]
            let x0 = Int((p.x * Double(columns)).rounded(.up))
            let x1 = Int((p.maxX * Double(columns)).rounded(.down))
            let y0 = Int((p.y * Double(rows)).rounded(.up))
            let y1 = Int((p.maxY * Double(rows)).rounded(.down))
            guard x1 > x0, y1 > y0 else { continue }
            for y in max(0, y0)..<min(rows, y1) {
                for x in max(0, x0)..<min(columns, x1) {
                    grid[y][x] = (y == y0 || y == y1 - 1 || x == x0 || x == x1 - 1) ? g : " "
                }
            }
        }
        return grid.map { String($0) }.joined(separator: "\n")
    }
}
