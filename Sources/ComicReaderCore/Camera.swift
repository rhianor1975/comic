import CoreGraphics
import Foundation

/// A camera over a page. Coordinates are "page pixels" (top-left origin, y down),
/// with `center` being the page point shown at the middle of the view and `scale`
/// the number of view points per page pixel.
///
/// All motion is clamped so the viewport never leaves the page, which is what keeps
/// zoom/pan feeling tight instead of floaty.
public struct Camera: Equatable {
    public var scale: CGFloat = 1
    public var center: CGPoint = .zero
    public var pageSize: CGSize = .zero
    public var viewSize: CGSize = .zero
    /// Multiplier applied to the fit scale limits (1.0 = default 10x). Set lower to tighten.
    public var maxZoomFactor: CGFloat = 10

    public init() {}

    public init(pageSize: CGSize, viewSize: CGSize) {
        self.pageSize = pageSize
        self.viewSize = viewSize
    }

    /// Scale at which the whole page fits inside the view.
    public var fitScale: CGFloat {
        guard pageSize.width > 0, pageSize.height > 0, viewSize.width > 0, viewSize.height > 0 else { return 1 }
        return min(viewSize.width / pageSize.width, viewSize.height / pageSize.height)
    }

    /// Scale at which the page width exactly fills the view width.
    public var fitWidthScale: CGFloat {
        guard pageSize.width > 0, viewSize.width > 0 else { return 1 }
        return viewSize.width / pageSize.width
    }

    public var minScale: CGFloat { fitScale }
    public var maxScale: CGFloat { fitScale * maxZoomFactor }

    /// Clamp a scale into the legal range.
    public func clampedScale(_ s: CGFloat) -> CGFloat {
        min(max(s, minScale), max(minScale, maxScale))
    }

    /// How tightly the center is constrained.
    public enum ClampMode {
        /// Panning/fitting: an axis that fits inside the view is dead-centered.
        case strict
        /// Zooming: an axis that fits may sit off-center so the point under the cursor
        /// stays put while zooming in (the page is still kept fully visible).
        case anchored
    }

    /// Clamp the center so the viewport stays on the page.
    public func clampedCenter(_ c: CGPoint, scale s: CGFloat, mode: ClampMode = .strict) -> CGPoint {
        let halfW = viewSize.width / 2 / s
        let halfH = viewSize.height / 2 / s
        var x = c.x, y = c.y
        if pageSize.width <= viewSize.width / s {
            switch mode {
            case .strict:
                x = pageSize.width / 2
            case .anchored:
                // Leave the axis free while zooming so the point under the cursor stays
                // put; it is recentered as soon as the gesture settles.
                break
            }
        } else {
            x = min(max(c.x, halfW), pageSize.width - halfW)
        }
        if pageSize.height <= viewSize.height / s {
            switch mode {
            case .strict:
                y = pageSize.height / 2
            case .anchored:
                break
            }
        } else {
            y = min(max(c.y, halfH), pageSize.height - halfH)
        }
        return CGPoint(x: x, y: y)
    }

    public mutating func clamp(mode: ClampMode = .strict) {
        scale = clampedScale(scale)
        center = clampedCenter(center, scale: scale, mode: mode)
    }

    /// Recenter axes that fit inside the view (used when a zoom gesture ends).
    public mutating func recenterFittedAxes() {
        center = clampedCenter(center, scale: scale, mode: .strict)
    }

    /// Whole page fitted and centered.
    public mutating func fitPage() {
        scale = clampedScale(fitScale)
        center = CGPoint(x: pageSize.width / 2, y: pageSize.height / 2)
        clamp()
    }

    /// Page width fills the view; top of the page shown.
    public mutating func fitWidth(topAligned: Bool = true) {
        scale = clampedScale(fitWidthScale)
        center = CGPoint(x: pageSize.width / 2, y: pageSize.height / 2)
        clamp()
        if topAligned { center.y = clampedCenter(CGPoint(x: center.x, y: 0), scale: scale).y }
        clamp()
    }

    /// Fit a normalized page rect (x,y,w,h in 0...1, top-left origin) into the view.
    public mutating func fit(panel: PanelRect, margin: CGFloat = 0.02) {
        let px = CGRect(x: panel.x * Double(pageSize.width),
                        y: panel.y * Double(pageSize.height),
                        width: panel.w * Double(pageSize.width),
                        height: panel.h * Double(pageSize.height))
        guard px.width > 0, px.height > 0 else { return }
        let availW = viewSize.width * (1 - margin * 2)
        let availH = viewSize.height * (1 - margin * 2)
        var s = min(availW / px.width, availH / px.height)
        // Never zoom out past fit-page while snapping to a panel that is the whole page,
        // and never zoom in past the legal maximum.
        s = clampedScale(s)
        scale = s
        center = CGPoint(x: px.midX, y: px.midY)
        clamp()
    }

    // MARK: - Coordinate conversion

    /// Rect in view coordinates where the page's top-left sits at `rect.origin`.
    public var pageOriginInView: CGPoint {
        CGPoint(x: viewSize.width / 2 - center.x * scale,
                y: viewSize.height / 2 - center.y * scale)
    }

    public func viewPoint(forPagePoint p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - center.x) * scale + viewSize.width / 2,
                y: (p.y - center.y) * scale + viewSize.height / 2)
    }

    public func pagePoint(forViewPoint v: CGPoint) -> CGPoint {
        CGPoint(x: (v.x - viewSize.width / 2) / scale + center.x,
                y: (v.y - viewSize.height / 2) / scale + center.y)
    }

    public func viewRect(forPageRect r: CGRect) -> CGRect {
        let o = viewPoint(forPagePoint: r.origin)
        return CGRect(x: o.x, y: o.y, width: r.width * scale, height: r.height * scale)
    }

    public func pageRect(forPanel p: PanelRect) -> CGRect {
        CGRect(x: p.x * Double(pageSize.width), y: p.y * Double(pageSize.height),
               width: p.w * Double(pageSize.width), height: p.h * Double(pageSize.height))
    }

    /// True when the page is taller than the view at the current scale (i.e. can scroll).
    public var canScrollVertically: Bool {
        pageSize.height * scale > viewSize.height + 0.5
    }

    public var canScrollHorizontally: Bool {
        pageSize.width * scale > viewSize.width + 0.5
    }

    /// Is the viewport at the bottom edge of the page?
    public var isAtBottom: Bool {
        let bottom = center.y + viewSize.height / 2 / scale
        return bottom >= pageSize.height - 0.5 / scale
    }

    public var isAtTop: Bool {
        let top = center.y - viewSize.height / 2 / scale
        return top <= 0.5 / scale
    }

    // MARK: - Motion

    /// Pan by a delta given in view points.
    public mutating func panByViewDelta(_ dx: CGFloat, _ dy: CGFloat) {
        center.x -= dx / scale
        center.y -= dy / scale
        clamp()
    }

    /// Zoom by `factor`, keeping the page point under `anchor` (view coords) fixed.
    /// Zooming all the way out snaps cleanly back to a fitted, centered page.
    public mutating func zoom(by factor: CGFloat, around anchor: CGPoint) {
        let pageAtAnchor = pagePoint(forViewPoint: anchor)
        let newScale = clampedScale(scale * factor)
        guard newScale != scale else { return }
        scale = newScale
        if newScale <= fitScale * 1.001 {
            fitPage()
            return
        }
        center = CGPoint(
            x: pageAtAnchor.x - (anchor.x - viewSize.width / 2) / newScale,
            y: pageAtAnchor.y - (anchor.y - viewSize.height / 2) / newScale
        )
        // Anchored clamp: the cursor's page point stays put, the page stays fully visible.
        center = clampedCenter(center, scale: scale, mode: .anchored)
    }

    /// Set an absolute scale around an anchor point.
    public mutating func setScale(_ s: CGFloat, around anchor: CGPoint) {
        zoom(by: clampedScale(s) / scale, around: anchor)
    }

    /// Interpolation for animated transitions (page-space center + multiplicative scale).
    public static func interpolate(_ a: Camera, _ b: Camera, t: CGFloat) -> Camera {
        var c = b
        let u = CGFloat(min(max(t, 0), 1))
        c.center = CGPoint(x: a.center.x + (b.center.x - a.center.x) * u,
                           y: a.center.y + (b.center.y - a.center.y) * u)
        // Interpolate in log space so zooming looks uniform.
        let sa = max(a.scale, 0.0001), sb = max(b.scale, 0.0001)
        c.scale = exp(log(sa) + (log(sb) - log(sa)) * u)
        c.pageSize = b.pageSize
        c.viewSize = b.viewSize
        c.maxZoomFactor = b.maxZoomFactor
        return c
    }

    /// True when the camera differs noticeably from `other`.
    public func differs(from other: Camera, tolerance: CGFloat = 0.001) -> Bool {
        abs(center.x - other.center.x) > pageSize.width * tolerance
            || abs(center.y - other.center.y) > pageSize.height * tolerance
            || abs(scale - other.scale) > max(0.0001, other.scale * 0.002)
    }
}
