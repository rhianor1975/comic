import CoreGraphics
import Foundation

/// Render a page as brightness-shaded ASCII. Lets a text-only agent (or a terminal)
/// inspect layout and verify panel detection without looking at pixels.
public enum PagePreview {
    private static let ramp: [Character] = Array(" .:-=+*#%@")

    public static func ascii(image: CGImage, columns: Int = 78, aspect: Double = 0.5) -> String {
        let srcW = image.width, srcH = image.height
        guard srcW > 0, srcH > 0 else { return "" }
        let w = max(8, columns)
        // Terminal cells are ~2x taller than wide, so squash rows by `aspect`.
        let h = max(4, Int((Double(w) * Double(srcH) / Double(srcW) * aspect).rounded()))
        var buf = [UInt8](repeating: 255, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return "" }

        var out = ""
        out.reserveCapacity(w * h + h)
        for y in 0..<h {
            for x in 0..<w {
                let lum = Int(buf[y * w + x])
                // Dark ink -> '#' (high ramp index), light paper -> ' '.
                let inv = 255 - lum
                let idx = min(ramp.count - 1, max(0, inv * (ramp.count - 1) / 255))
                out.append(ramp[idx])
            }
            out.append("\n")
        }
        return out
    }

    /// Ink statistics for a page, useful for tuning detection thresholds.
    public static func inkStats(image: CGImage, columns: Int = 400) -> (whiteFraction: Double, darkFraction: Double, meanLum: Double) {
        let srcW = image.width, srcH = image.height
        guard srcW > 0, srcH > 0 else { return (0, 0, 0) }
        let w = max(8, min(columns, srcW))
        let h = max(8, Int((Double(w) * Double(srcH) / Double(srcW)).rounded()))
        var buf = [UInt8](repeating: 255, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return (0, 0, 0) }
        var white = 0, dark = 0, sum = 0
        for v in buf {
            if v > 235 { white += 1 }
            if v < 200 { dark += 1 }
            sum += Int(v)
        }
        let n = Double(buf.count)
        return (Double(white) / n, Double(dark) / n, Double(sum) / n)
    }
}
