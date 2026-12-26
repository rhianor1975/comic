import CoreGraphics
import CoreImage
import Foundation

/// How a page is cleaned up for the screen. The comic's file is never changed.
public enum PageLook: Int, CaseIterable {
    case original, clean, vivid, smooth

    public var name: String {
        switch self {
        case .original: return "Original"
        case .clean: return "Clean"      // white paper, black ink
        case .vivid: return "Vivid"      // and stronger colour
        case .smooth: return "Smooth"    // and printing dots smoothed away
        }
    }

    public var next: PageLook { PageLook(rawValue: rawValue + 1) ?? .original }

    // Filters work on sRGB values as stored, the way levels are set in a photo editor.
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])

    public func apply(to page: CGImage) -> CGImage {
        guard self != .original else { return page }
        var image = CIImage(cgImage: page)
        let area = image.extent, scale = Double(page.width) / 1230

        if self == .smooth {
            image = image.clampedToExtent()
            for _ in 0..<(scale > 1.5 ? 2 : 1) { image = image.applyingFilter("CIMedianFilter") }
            image = image.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.06, "inputSharpness": 0.3])
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 0.6 * max(0.7, scale)])
                .cropped(to: area)
        }

        let (black, white) = PageLook.levels(of: page)
        let gain = (0..<3).map { 1 / (white[$0] - black[$0]) }
        image = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain[0], y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain[1], z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain[2], w: 0),
            "inputBiasVector": CIVector(x: -black[0] * gain[0], y: -black[1] * gain[1], z: -black[2] * gain[2], w: 0),
        ]).applyingFilter("CIColorClamp")
        if self != .clean {
            image = image.applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.2])
        }
        image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: self == .smooth
            ? ["inputRadius": 2.0 * max(0.7, scale), "inputIntensity": 0.9]
            : ["inputRadius": 1.5, "inputIntensity": 0.35]).cropped(to: area)
        return PageLook.context.createCGImage(image, from: area, format: .RGBA8, colorSpace: PageLook.space) ?? page
    }

    /// What this page has for ink black and paper white, per channel. Pages with no paper to go by
    /// keep their white, so a night scene is not blown out and a golden sunset is not bleached.
    static func levels(of page: CGImage) -> (black: [Double], white: [Double]) {
        let none = ([0.0, 0, 0], [1.0, 1, 1])
        let w = 300, h = max(1, w * page.height / max(1, page.width))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return none }
        ctx.interpolationQuality = .none   // averaging would lose the ink
        ctx.draw(page, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return none }
        var black = [0.0, 0, 0], white = [1.0, 1, 1]
        for c in 0..<3 {
            var counts = [Int](repeating: 0, count: 256)
            for i in 0..<w * h { counts[Int(p[i * 4 + c])] += 1 }
            func value(at share: Double) -> Double {
                var sum = 0
                for v in 0..<256 { sum += counts[v]; if Double(sum) >= share * Double(w * h) { return Double(v) / 255 } }
                return 1
            }
            black[c] = min(0.3, value(at: 0.02))
            white[c] = value(at: 0.95)
        }
        let brightest = white.max()!
        // Old paper is a pale yellow or grey: red strongest, blue weakest, none far behind.
        let paper = brightest > 0.7 && white.min()! > brightest * 0.68
            && white[0] >= white[1] - 0.03 && white[1] >= white[2] - 0.03
        if !paper { white = [Double](repeating: brightest > 0.7 ? brightest : 1, count: 3) }
        return (black, white)
    }
}
