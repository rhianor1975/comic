import CoreGraphics
import Foundation

/// Draw a bitmap upright into a *flipped* (y-down) context such as an `NSView` with
/// `isFlipped == true`. `CGContext.draw(_:in:)` assumes a y-up space, so without the
/// local flip the page comes out mirrored vertically — the classic "upside down comic" bug.
public func drawImageInFlippedContext(
    _ image: CGImage,
    in rect: CGRect,
    ctx: CGContext,
    interpolation: CGInterpolationQuality = .high
) {
    ctx.saveGState()
    ctx.interpolationQuality = interpolation
    ctx.setShouldAntialias(true)
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    ctx.restoreGState()
}
