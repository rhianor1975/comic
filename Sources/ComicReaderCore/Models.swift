import CoreGraphics
import Foundation

/// A panel in page-normalized coordinates (0...1, origin top-left, y grows downward).
public struct PanelRect: Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var midX: Double { x + w / 2 }
    public var midY: Double { y + h / 2 }
    public var area: Double { w * h }

    /// Grow the rect by a fraction of the page on each side, clamped to the page.
    public func padded(_ fraction: Double) -> PanelRect {
        let dx = fraction * max(w, 0.02)
        let dy = fraction * max(h, 0.02)
        return PanelRect(
            x: max(0, x - dx), y: max(0, y - dy),
            w: min(1, maxX + dx) - max(0, x - dx),
            h: min(1, maxY + dy) - max(0, y - dy)
        )
    }

    public func clamped() -> PanelRect {
        let cx = min(max(x, 0), 1)
        let cy = min(max(y, 0), 1)
        return PanelRect(x: cx, y: cy, w: min(w, 1 - cx), h: min(h, 1 - cy))
    }

    public func intersects(_ o: PanelRect) -> Bool {
        !(maxX <= o.x || o.maxX <= x || maxY <= o.y || o.maxY <= y)
    }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }

    public init(_ r: CGRect) {
        self.init(x: Double(r.minX), y: Double(r.minY), w: Double(r.width), h: Double(r.height))
    }
}

/// How the viewer shows a page.
public enum ViewMode: String {
    /// Whole page fitted to the window (CDisplay behaviour).
    case fitPage
    /// Page width matches window width; scroll vertically.
    case fitWidth
    /// Panel-guided: one panel at a time, snapped and fit to window.
    case guided
    /// Panel/section scrolling without snapping (viewport eases down the page).
    case scroll
}

/// A book's physical layout, used to decide page pairing for spreads.
public enum PageLayout: String, Codable {
    case single
    case spread
}

/// Reading direction for panel/page navigation.
public enum ReadingDirection: String, Codable {
    case leftToRight
    case rightToLeft
}
