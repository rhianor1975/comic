import CoreGraphics
import Foundation

/// Picks the colour around the page so it carries on the page's own border: black round a black
/// page, white round a white one, cream round old newsprint.
public enum BackgroundSampler {

    /// An sRGB colour. Draw it with `cgColor`, or it will not quite match the page.
    public struct Color: Equatable {
        public var r: Double
        public var g: Double
        public var b: Double

        public init(r: Double, g: Double, b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }

        public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    }

    /// The background for the pages on screen. A clear border colour is used exactly as it is.
    /// Where art runs to the edge there is none, so it is plain black or white, whichever the
    /// edge is nearer to: a blend would only be grey.
    public static func surround(of images: [CGImage]) -> Color? {
        let edge = images.flatMap(border(of:))
        guard !edge.isEmpty else { return nil }
        var bins = [Int](repeating: 0, count: 4096)
        for p in edge { bins[p.r / 16 * 256 + p.g / 16 * 16 + p.b / 16] += 1 }
        let top = bins.indices.max { bins[$0] < bins[$1] }!
        let (r, g, b) = (top / 256 * 16 + 8, top / 16 % 16 * 16 + 8, top % 16 * 16 + 8)
        let near = edge.filter { abs($0.r - r) < 24 && abs($0.g - g) < 24 && abs($0.b - b) < 24 }
        let n = Double(max(1, near.count)) * 255, share = Double(near.count) / Double(edge.count)
        let common = Color(r: Double(near.reduce(0) { $0 + $1.r }) / n, g: Double(near.reduce(0) { $0 + $1.g }) / n,
                           b: Double(near.reduce(0) { $0 + $1.b }) / n)
        let light = 0.299 * common.r + 0.587 * common.g + 0.114 * common.b
        if share >= 0.8 || (share >= 0.25 && (light < 0.12 || light > 0.75)) { return common }
        let bright = edge.filter { $0.r + $0.g + $0.b > 540 }.count, dark = edge.filter { $0.r + $0.g + $0.b < 225 }.count
        return bright > dark ? Color(r: 1, g: 1, b: 1) : Color(r: 0, g: 0, b: 0)
    }

    /// The outermost 2% of a page, from a 100px-wide copy.
    private static func border(of image: CGImage) -> [(r: Int, g: Int, b: Int)] {
        guard image.width > 0, image.height > 0 else { return [] }
        let w = 100, h = max(8, w * image.height / image.width)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        var out: [(r: Int, g: Int, b: Int)] = []
        for y in 0..<h {
            for x in 0..<w where x < 2 || x >= w - 2 || y < 2 || y >= h - 2 {
                let i = (y * w + x) * 4
                out.append((Int(p[i]), Int(p[i + 1]), Int(p[i + 2])))
            }
        }
        return out
    }

    /// Mix two samples by weight (used to fade from one background to the next).
    public static func mix(_ a: Color, _ b: Color, weightOfA: Double) -> Color {
        let t = min(max(weightOfA, 0), 1)
        return Color(
            r: a.r * t + b.r * (1 - t),
            g: a.g * t + b.g * (1 - t),
            b: a.b * t + b.b * (1 - t)
        )
    }
}
