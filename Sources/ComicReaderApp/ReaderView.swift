import AppKit
import ComicReaderCore
import QuartzCore

protocol ReaderViewDelegate: AnyObject {
    func readerViewDidRequestNext(_ view: ReaderView)
    func readerViewDidRequestPrevious(_ view: ReaderView)
    func readerView(_ view: ReaderView, didClickAt point: CGPoint, canvasSize: CGSize, clickCount: Int)
    func readerViewDidStartInteraction(_ view: ReaderView)
    func readerView(_ view: ReaderView, didEditPanels panels: [PanelRect])
    func readerViewDidRequestAutoDetect(_ view: ReaderView)
}

/// The reading canvas: draws the page through a `Camera`, animates camera moves,
/// and hosts the panel editor when `isEditingPanels` is on.
final class ReaderView: NSView {
    weak var delegate: ReaderViewDelegate?

    // MARK: Content

    var image: CGImage? {
        didSet { needsDisplay = true }
    }

    var pageSize: CGSize = .zero {
        didSet {
            camera.pageSize = pageSize
            camera.viewSize = bounds.size
            needsDisplay = true
        }
    }

    private(set) var camera = Camera()

    /// Detected/edited panels for the current page (reading order).
    var panels: [PanelRect] = [] {
        didSet { needsDisplay = true }
    }

    /// Which panel is currently focused in guided mode.
    var currentPanelIndex: Int = -1 {
        didSet { needsDisplay = true }
    }

    var isEditingPanels: Bool = false {
        didSet {
            if !isEditingPanels { selectedPanel = nil; dragState = .idle }
            needsDisplay = true
        }
    }

    var showsPanelGuides: Bool = false {
        didSet { needsDisplay = true }
    }

    /// Manga: the left side of the screen and the left arrow go forward.
    var isRightToLeft = false

    /// A word shown large for a moment, such as the look just chosen.
    private var message: (text: String, detail: String)?
    private var messageTimer: Timer?

    func showMessage(_ text: String, detail: String = "", stays: Bool = false) {
        message = (text, detail)
        needsDisplay = true
        messageTimer?.invalidate()
        messageTimer = stays ? nil : Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            self?.hideMessage()
        }
    }

    func hideMessage() {
        messageTimer?.invalidate()
        message = nil
        needsDisplay = true
    }

    private func drawMessage(_ ctx: CGContext) {
        guard let message else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let text = NSMutableAttributedString(string: message.text, attributes: [
            .font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: style])
        if !message.detail.isEmpty {
            text.append(NSAttributedString(string: "\n" + message.detail, attributes: [
                .font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor(white: 0.8, alpha: 1), .paragraphStyle: style]))
        }
        // Long file names wrap.
        let limit = CGSize(width: max(100, min(900, bounds.width - 120)), height: bounds.height)
        let size = text.boundingRect(with: limit, options: .usesLineFragmentOrigin).size
        let w = ceil(size.width), h = ceil(size.height)
        let box = CGRect(x: bounds.midX - w / 2 - 26, y: isFlipped ? 46 : bounds.maxY - h - 70, width: w + 52, height: h + 24)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.85))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.fillPath()
        text.draw(with: CGRect(x: box.minX + 26, y: box.minY + 12, width: w, height: h), options: .usesLineFragmentOrigin)
    }

    /// Keyboard map overlay, toggled with `?` or ⌘/.
    var showsHelp: Bool = false {
        didSet { needsDisplay = true }
    }

    // MARK: Adaptive background (CDisplay-style)

    /// Used when the adaptive background is off.
    static let plainBackground = BackgroundSampler.Color(r: 0.08, g: 0.08, b: 0.08)

    /// Current surround colour; animated towards `bgTarget` so page turns don't flash.
    private var bgCurrent = ReaderView.plainBackground
    private var bgFrom = ReaderView.plainBackground
    private var bgTarget = ReaderView.plainBackground
    private var bgAnimStart: CFTimeInterval = 0
    private var bgAnimTimer: Timer?
    private let bgAnimDuration: TimeInterval = 0.20

    /// Set the surround colour to match the page's paper.
    func setBackground(_ color: BackgroundSampler.Color, animated: Bool) {
        bgAnimTimer?.invalidate()
        bgAnimTimer = nil
        if animated, color != bgTarget {
            bgFrom = bgCurrent
            bgTarget = color
            bgAnimStart = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.tickBackground()
            }
            RunLoop.main.add(t, forMode: .common)
            bgAnimTimer = t
        } else {
            bgCurrent = color
            bgTarget = color
            needsDisplay = true
        }
    }

    private func tickBackground() {
        let raw = min(max((CACurrentMediaTime() - bgAnimStart) / bgAnimDuration, 0), 1)
        let t = CGFloat(raw < 0.5 ? 2 * raw * raw : 1 - pow(-2 * raw + 2, 2) / 2)
        bgCurrent = BackgroundSampler.mix(bgTarget, bgFrom, weightOfA: Double(t))
        needsDisplay = true
        if raw >= 1 {
            bgCurrent = bgTarget
            bgAnimTimer?.invalidate()
            bgAnimTimer = nil
            needsDisplay = true
        }
    }

    var currentBackground: BackgroundSampler.Color { bgCurrent }

    // MARK: Panel-editor state

    private var selectedPanel: Int?
    private enum DragMode {
        case idle
        case creating(origin: CGPoint)
        case moving(index: Int, grabOffset: CGPoint)
        case resizing(index: Int, handle: Handle, original: CGRect)
        case panning(last: CGPoint)
    }
    private var dragState: DragMode = .idle
    private enum Handle: Int, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }
    private let handleSize: CGFloat = 9

    // MARK: Spotlight

    /// The panel being read: everything outside it is darkened so it stands out. It moves with the
    /// next `setCamera`.
    var spotlight: PanelRect? { didSet { spotFrom = spotShown } }
    private var spotFrom: PanelRect?
    private var spotShown: PanelRect?

    private func drawSpotlight(_ ctx: CGContext) {
        guard let p = spotShown else { return }
        let r = viewRect(forPanel: p)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.92))
        ctx.addRect(bounds)
        ctx.addRect(r.insetBy(dx: -4, dy: -4).intersection(bounds))
        ctx.fillPath(using: .evenOdd)
    }

    // MARK: Animation

    private var animTimer: Timer?
    private var animFrom = Camera()
    private var animTo = Camera()
    private var animStart: CFTimeInterval = 0
    private var animDuration: TimeInterval = 0.17

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1).cgColor
        camera.viewSize = frameRect.size
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func setFrameSize(_ newSize: NSSize) {
        let old = camera.viewSize
        super.setFrameSize(newSize)
        camera.viewSize = newSize
        // Keep the same page region in view on resize.
        if old != newSize, pageSize != .zero {
            camera.clamp()
        }
        needsDisplay = true
    }

    // MARK: Camera API

    /// Update the camera without animation (used for the first page).
    func setCamera(_ c: Camera, animated: Bool) {
        stopAnimation()
        if animated {
            var target = c
            target.pageSize = pageSize
            target.viewSize = bounds.size
            target.clamp()
            guard target.differs(from: camera) else { needsDisplay = true; return }
            if spotlight != nil, let from = spotFrom { spotShown = from }
            animFrom = camera
            animTo = target
            animStart = CACurrentMediaTime()
            animDuration = 0.17
            let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                self?.tickAnimation()
            }
            RunLoop.main.add(timer, forMode: .common)
            animTimer = timer
        } else {
            camera = c
            camera.pageSize = pageSize
            camera.viewSize = bounds.size
            camera.clamp()
            needsDisplay = true
        }
    }

    func stopAnimation() {
        spotShown = spotlight
        animTimer?.invalidate()
        animTimer = nil
    }

    private func tickAnimation() {
        guard animTimer != nil else { return }
        let elapsed = CACurrentMediaTime() - animStart
        let raw = min(max(elapsed / animDuration, 0), 1)
        // easeInOutCubic — snappy start, gentle settle.
        let t = raw < 0.5 ? 4 * raw * raw * raw : 1 - pow(-2 * raw + 2, 3) / 2
        if let a = spotFrom, let b = spotlight {
            spotShown = PanelRect(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t,
                                  w: a.w + (b.w - a.w) * t, h: a.h + (b.h - a.h) * t)
        }
        camera = Camera.interpolate(animFrom, animTo, t: CGFloat(t))
        needsDisplay = true
        if raw >= 1 {
            camera = animTo
            stopAnimation()
            needsDisplay = true
        }
    }

    /// Apply a free zoom/pan gesture. Cancels any running animation.
    private func mutateCamera(_ body: (inout Camera) -> Void) {
        stopAnimation()
        delegate?.readerViewDidStartInteraction(self)
        body(&camera)
        camera.clamp()
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(bgCurrent.cgColor)
        ctx.fill(bounds)

        if let img = image, pageSize.width > 0, pageSize.height > 0 {
            let rect = CGRect(origin: camera.pageOriginInView,
                              size: CGSize(width: pageSize.width * camera.scale,
                                           height: pageSize.height * camera.scale))
            // This view is flipped (y grows downward), so the bitmap goes through the
            // shared y-up helper — otherwise the page renders upside down.
            drawImageInFlippedContext(
                img, in: rect, ctx: ctx,
                interpolation: camera.scale < 0.9 ? .medium : .high
            )
            // Hairline edge on the plain background only; an adaptive one should run into the page.
            if bgTarget == Self.plainBackground {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor(calibratedWhite: 1, alpha: 0.10).cgColor)
                ctx.setLineWidth(1)
                ctx.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
                ctx.restoreGState()
            }
        }

        if !isEditingPanels {
            drawSpotlight(ctx)
        }
        if showsPanelGuides && !isEditingPanels {
            drawGuides(ctx)
        }
        if isEditingPanels {
            drawEditor(ctx)
        }
        if showsHelp {
            drawHelp()
        }
        drawMessage(ctx)
    }

    private func drawHelp() {
        let rows: [(String, String)] = [
            ("→ ↓ Space PageDown", "next panel / page"),
            ("← ↑ Shift-Space PageUp", "previous panel / page"),
            ("click right / left 25%", "next / previous"),
            ("1  2  3  4", "Fit Page · Fit Width · Guided · Scroll"),
            ("E", "panel editor (drag to add, ⌫ deletes, R re-detects)"),
            ("D  ·  M", "double-page spread · right-to-left manga (per folder)"),
            ("C", "look: Original · Clean · Vivid · Smooth (per folder)"),
            ("G", "go to page"),
            ("N  /  P", "next / previous comic in the folder"),
            ("+  −  0", "zoom in · out · reset"),
            ("F  ·  S", "full screen · status bar"),
            ("B", "background matches the page"),
            ("pinch / ⌘+wheel", "zoom around the pointer"),
            ("wheel", "pan; runs off the edge into the next page"),
            ("double-click", "jump in/out of guided mode at that panel"),
        ]
        let w: CGFloat = 520, rowH: CGFloat = 22, pad: CGFloat = 18
        let h = CGFloat(rows.count) * rowH + 62
        let box = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedWhite: 0.05, alpha: 0.93).cgColor)
        let path = CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor(calibratedWhite: 1, alpha: 0.18).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 0.95, alpha: 1),
        ]
        let keyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor(calibratedRed: 0.55, green: 0.85, blue: 1, alpha: 1),
        ]
        let descAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.78, alpha: 1),
        ]
        ("Keys — press any key to close" as NSString)
            .draw(at: CGPoint(x: box.minX + pad, y: box.minY + pad - 4), withAttributes: titleAttrs)
        var y = box.minY + pad + 22
        for (key, desc) in rows {
            (key as NSString).draw(at: CGPoint(x: box.minX + pad, y: y), withAttributes: keyAttrs)
            (desc as NSString).draw(at: CGPoint(x: box.minX + pad + 196, y: y), withAttributes: descAttrs)
            y += rowH
        }
    }

    private func drawGuides(_ ctx: CGContext) {
        guard !panels.isEmpty else { return }
        for (i, p) in panels.enumerated() {
            let r = viewRect(forPanel: p)
            let active = i == currentPanelIndex
            ctx.setStrokeColor(active
                ? NSColor(calibratedRed: 0.2, green: 0.9, blue: 1, alpha: 0.95).cgColor
                : NSColor(calibratedRed: 1, green: 1, blue: 1, alpha: 0.18).cgColor)
            ctx.setLineWidth(active ? 2 : 1)
            ctx.stroke(r)
        }
    }

    private func drawEditor(_ ctx: CGContext) {
        // Panel boxes
        for (i, p) in panels.enumerated() {
            let r = viewRect(forPanel: p)
            let sel = selectedPanel == i
            ctx.setStrokeColor(sel
                ? NSColor.systemYellow.cgColor
                : NSColor(calibratedRed: 0.2, green: 1, blue: 0.4, alpha: 0.95).cgColor)
            ctx.setLineWidth(sel ? 2.5 : 1.5)
            ctx.stroke(r)
            if sel {
                ctx.setFillColor(NSColor(calibratedRed: 0.2, green: 1, blue: 0.4, alpha: 0.08).cgColor)
                ctx.fill(r)
                // Handles
                ctx.setFillColor(NSColor.systemYellow.cgColor)
                for h in Handle.allCases {
                    let c = handleCenter(for: h, in: r)
                    ctx.fill(CGRect(x: c.x - handleSize / 2, y: c.y - handleSize / 2,
                                    width: handleSize, height: handleSize))
                }
            }
            // Index badge
            let label = "\(i + 1)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
                .foregroundColor: NSColor.black,
                .backgroundColor: NSColor(calibratedRed: 0.2, green: 1, blue: 0.4, alpha: 0.9),
            ]
            (label as NSString).draw(at: CGPoint(x: r.minX + 4, y: r.minY + 3), withAttributes: attrs)
        }
        if case .creating(let origin) = dragState {
            let cur = dragCurrent
            let r = CGRect(x: min(origin.x, cur.x), y: min(origin.y, cur.y),
                           width: abs(cur.x - origin.x), height: abs(cur.y - origin.y))
            ctx.setStrokeColor(NSColor.systemOrange.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [])
        }
    }

    // MARK: Geometry helpers

    private func viewRect(forPanel p: PanelRect) -> CGRect {
        camera.viewRect(forPageRect: camera.pageRect(forPanel: p))
    }

    private func panelRect(fromViewRect r: CGRect) -> PanelRect {
        let a = camera.pagePoint(forViewPoint: CGPoint(x: r.minX, y: r.minY))
        let b = camera.pagePoint(forViewPoint: CGPoint(x: r.maxX, y: r.maxY))
        guard pageSize.width > 0, pageSize.height > 0 else { return PanelRect(x: 0, y: 0, w: 0, h: 0) }
        return PanelRect(
            x: Double(a.x / pageSize.width), y: Double(a.y / pageSize.height),
            w: Double((b.x - a.x) / pageSize.width), h: Double((b.y - a.y) / pageSize.height)
        ).clamped()
    }

    private func handleCenter(for h: Handle, in r: CGRect) -> CGPoint {
        switch h {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        }
    }

    private func hitHandle(at p: CGPoint) -> (Int, Handle)? {
        guard let sel = selectedPanel, sel < panels.count else { return nil }
        let r = viewRect(forPanel: panels[sel])
        let tol = handleSize / 2 + 3
        for h in Handle.allCases {
            let c = handleCenter(for: h, in: r)
            if abs(p.x - c.x) <= tol && abs(p.y - c.y) <= tol { return (sel, h) }
        }
        return nil
    }

    // MARK: Mouse

    private var dragCurrent: CGPoint = .zero
    private var mouseDownPoint: CGPoint = .zero
    private var didDrag = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        mouseDownPoint = p
        dragCurrent = p
        didDrag = false
        stopAnimation()

        if isEditingPanels {
            if let (idx, h) = hitHandle(at: p) {
                let r = viewRect(forPanel: panels[idx])
                dragState = .resizing(index: idx, handle: h, original: r)
                return
            }
            // Click on an existing panel?
            if let idx = panels.firstIndex(where: { viewRect(forPanel: $0).contains(p) }) {
                selectedPanel = idx
                let r = viewRect(forPanel: panels[idx])
                dragState = .moving(index: idx, grabOffset: CGPoint(x: p.x - r.minX, y: p.y - r.minY))
                needsDisplay = true
                return
            }
            // Otherwise start creating a new panel.
            selectedPanel = nil
            dragState = .creating(origin: p)
            needsDisplay = true
            return
        }

        // Reading mode: drag pans when zoomed in.
        dragState = .panning(last: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        dragCurrent = p
        if hypot(p.x - mouseDownPoint.x, p.y - mouseDownPoint.y) > 3 { didDrag = true }

        switch dragState {
        case .idle:
            break
        case .creating:
            needsDisplay = true
        case .moving(let idx, let grab):
            guard idx < panels.count else { break }
            var r = viewRect(forPanel: panels[idx])
            r.origin = CGPoint(x: p.x - grab.x, y: p.y - grab.y)
            panels[idx] = panelRect(fromViewRect: r)
            needsDisplay = true
        case .resizing(let idx, let handle, let orig):
            guard idx < panels.count else { break }
            var r = orig
            switch handle {
            case .topLeft:
                r = CGRect(x: p.x, y: p.y, width: orig.maxX - p.x, height: orig.maxY - p.y)
            case .top:
                r = CGRect(x: orig.minX, y: p.y, width: orig.width, height: orig.maxY - p.y)
            case .topRight:
                r = CGRect(x: orig.minX, y: p.y, width: p.x - orig.minX, height: orig.maxY - p.y)
            case .right:
                r = CGRect(x: orig.minX, y: orig.minY, width: p.x - orig.minX, height: orig.height)
            case .bottomRight:
                r = CGRect(x: orig.minX, y: orig.minY, width: p.x - orig.minX, height: p.y - orig.minY)
            case .bottom:
                r = CGRect(x: orig.minX, y: orig.minY, width: orig.width, height: p.y - orig.minY)
            case .bottomLeft:
                r = CGRect(x: p.x, y: orig.minY, width: orig.maxX - p.x, height: p.y - orig.minY)
            case .left:
                r = CGRect(x: p.x, y: orig.minY, width: orig.maxX - p.x, height: orig.height)
            }
            // Normalize inverted rects from over-dragging past the anchor.
            if r.size.width < 0 { r.origin.x += r.size.width; r.size.width = -r.size.width }
            if r.size.height < 0 { r.origin.y += r.size.height; r.size.height = -r.size.height }
            panels[idx] = panelRect(fromViewRect: r)
            needsDisplay = true
        case .panning(let last):
            camera.panByViewDelta(last.x - p.x, last.y - p.y)
            dragState = .panning(last: p)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)

        if isEditingPanels {
            switch dragState {
            case .creating(let origin):
                let r = CGRect(x: min(origin.x, p.x), y: min(origin.y, p.y),
                               width: abs(p.x - origin.x), height: abs(p.y - origin.y))
                if r.width > 12, r.height > 12 {
                    let pr = panelRect(fromViewRect: r)
                    if pr.w > 0.01, pr.h > 0.01 {
                        panels.append(pr)
                        selectedPanel = panels.count - 1
                        delegate?.readerView(self, didEditPanels: panels)
                    }
                }
            case .moving(let idx, _):
                if didDrag, idx < panels.count {
                    delegate?.readerView(self, didEditPanels: panels)
                }
            case .resizing(let idx, _, _):
                if didDrag, idx < panels.count {
                    // A resize that collapses the panel removes it.
                    if panels[idx].w < 0.02 || panels[idx].h < 0.02 {
                        panels.remove(at: idx)
                        selectedPanel = nil
                    }
                    delegate?.readerView(self, didEditPanels: panels)
                }
            case .panning, .idle:
                break
            }
            dragState = .idle
            needsDisplay = true
            return
        }

        dragState = .idle
        if !didDrag {
            delegate?.readerView(self, didClickAt: p, canvasSize: bounds.size, clickCount: event.clickCount)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Fit Page", action: #selector(contextFitPage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Guided (panel) mode", action: #selector(contextGuided), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Edit panels", action: #selector(contextEdit), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func contextFitPage() { window?.windowController?.perform(NSSelectorFromString("actionFitPage:"), with: nil) }
    @objc private func contextGuided() { window?.windowController?.perform(NSSelectorFromString("actionGuidedMode:"), with: nil) }
    @objc private func contextEdit() { window?.windowController?.perform(NSSelectorFromString("actionTogglePanelEditor:"), with: nil) }

    // MARK: Trackpad / wheel

    override func scrollWheel(with event: NSEvent) {
        guard pageSize != .zero else { return }
        stopAnimation()
        delegate?.readerViewDidStartInteraction(self)
        let precise = event.hasPreciseScrollingDeltas
        let mult: CGFloat = precise ? 1 : 14
        let dx = event.scrollingDeltaX * mult
        let dy = event.scrollingDeltaY * mult

        if event.modifierFlags.contains(.command) {
            // ⌘+wheel = zoom around cursor (predictable, anchored).
            let anchor = convert(event.locationInWindow, from: nil)
            let factor = 1 + (dy / 260)
            camera.zoom(by: factor, around: anchor)
            needsDisplay = true
            scheduleZoomSettle()
            return
        }

        // Page-fits-on-screen case: wheel steps pages, CDisplay style.
        if !camera.canScrollVertically && abs(dy) > 0.5 {
            wheelAccumulator += dy
            if abs(wheelAccumulator) > 42 {
                let forward = wheelAccumulator < 0  // swiping up advances
                wheelAccumulator = 0
                if forward { delegate?.readerViewDidRequestNext(self) }
                else { delegate?.readerViewDidRequestPrevious(self) }
            }
            return
        }
        wheelAccumulator = 0
        if camera.canScrollHorizontally && abs(dx) > 0.1 {
            camera.panByViewDelta(dx, 0)
        }
        let before = camera.center.y
        camera.panByViewDelta(0, dy)
        needsDisplay = true

        // Run off the bottom (or top) edge: keep accumulating, then flip the page —
        // this is the CDisplay wheel-at-the-end-of-a-page behaviour.
        let clamped = abs(camera.center.y - before) < 0.5
        if clamped, abs(dy) > 0.5 {
            if camera.isAtBottom && dy < 0 {
                edgeAccumulator += -dy
                if edgeAccumulator > 55 {
                    edgeAccumulator = 0
                    delegate?.readerViewDidRequestNext(self)
                }
            } else if camera.isAtTop && dy > 0 {
                edgeAccumulator += dy
                if edgeAccumulator > 55 {
                    edgeAccumulator = 0
                    delegate?.readerViewDidRequestPrevious(self)
                }
            } else {
                edgeAccumulator = 0
            }
        } else {
            edgeAccumulator = 0
        }
    }

    private var wheelAccumulator: CGFloat = 0
    private var edgeAccumulator: CGFloat = 0
    private var zoomSettleTimer: Timer?

    /// After a burst of ⌘-wheel zooming stops, recenter any axis that now fits.
    private func scheduleZoomSettle() {
        zoomSettleTimer?.invalidate()
        let t = Timer(timeInterval: 0.22, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.mutateCamera { $0.recenterFittedAxes() }
        }
        RunLoop.main.add(t, forMode: .common)
        zoomSettleTimer = t
    }

    override func magnify(with event: NSEvent) {
        guard pageSize != .zero else { return }
        let anchor = convert(event.locationInWindow, from: nil)
        mutateCamera { cam in
            cam.zoom(by: 1 + event.magnification, around: anchor)
        }
        // When the pinch ends, settle any axis that now fits back to center.
        if event.phase == .ended || event.phase == .cancelled {
            mutateCamera { cam in cam.recenterFittedAxes() }
        }
    }

    override func smartMagnify(with event: NSEvent) {
        // Two-finger double tap: toggle between fit-page and 2x at that point.
        let anchor = convert(event.locationInWindow, from: nil)
        mutateCamera { cam in
            let target = cam.fitScale * 2
            if abs(cam.scale - cam.fitScale) < cam.fitScale * 0.02 {
                cam.setScale(target, around: anchor)
            } else {
                cam.fitPage()
            }
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers ?? ""
        let keyCode = event.keyCode
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Any key dismisses the keyboard map.
        if showsHelp {
            showsHelp = false
            return
        }

        if isEditingPanels && mods.isEmpty {
            switch keyCode {
            case 51, 117:  // delete / forward delete
                if let s = selectedPanel, s < panels.count {
                    panels.remove(at: s)
                    selectedPanel = nil
                    delegate?.readerView(self, didEditPanels: panels)
                    needsDisplay = true
                }
                return
            case 53:  // escape leaves the editor
                isEditingPanels = false
                window?.windowController?.perform(NSSelectorFromString("actionTogglePanelEditor:"), with: nil)
                return
            case 15:  // R = re-run auto detection on this page
                delegate?.readerViewDidRequestAutoDetect(self)
                return
            case 49, 36, 76, 121, 116, 123, 124, 125, 126:
                // Space / Return / PageUp / PageDown / arrows would drag the page out from
                // under the mouse while drawing panels, so they are inert here.
                return
            default:
                break
            }
        }

        switch keyCode {
        case 49, 36:  // space, return
            if event.modifierFlags.contains(.shift) { delegate?.readerViewDidRequestPrevious(self) }
            else { delegate?.readerViewDidRequestNext(self) }
        case 123, 124:  // left, right
            if (keyCode == 123) != isRightToLeft { delegate?.readerViewDidRequestPrevious(self) }
            else { delegate?.readerViewDidRequestNext(self) }
        case 126:  // up
            delegate?.readerViewDidRequestPrevious(self)
        case 125:  // down
            delegate?.readerViewDidRequestNext(self)
        case 121:  // page down
            delegate?.readerViewDidRequestNext(self)
        case 116:  // page up
            delegate?.readerViewDidRequestPrevious(self)
        default:
            // Command shortcuts go up the responder chain.
            if mods.contains(.command) {
                interpretKeyEvents([event])
            } else {
                switch chars.lowercased() {
                case "1": window?.windowController?.perform(NSSelectorFromString("actionFitPage:"), with: nil)
                case "2": window?.windowController?.perform(NSSelectorFromString("actionFitWidth:"), with: nil)
                case "3": window?.windowController?.perform(NSSelectorFromString("actionGuidedMode:"), with: nil)
                case "4": window?.windowController?.perform(NSSelectorFromString("actionScrollMode:"), with: nil)
                case "e": window?.windowController?.perform(NSSelectorFromString("actionTogglePanelEditor:"), with: nil)
                case "d": window?.windowController?.perform(NSSelectorFromString("actionToggleSpread:"), with: nil)
                case "m": window?.windowController?.perform(NSSelectorFromString("actionToggleDirection:"), with: nil)
                case "f": window?.windowController?.perform(NSSelectorFromString("actionToggleFullScreen:"), with: nil)
                case "g": window?.windowController?.perform(NSSelectorFromString("actionGoToPage:"), with: nil)
                case "+", "=": window?.windowController?.perform(NSSelectorFromString("actionZoomIn:"), with: nil)
                case "-", "_": window?.windowController?.perform(NSSelectorFromString("actionZoomOut:"), with: nil)
                case "0": window?.windowController?.perform(NSSelectorFromString("actionResetZoom:"), with: nil)
                case "b": window?.windowController?.perform(NSSelectorFromString("actionToggleAdaptiveBackground:"), with: nil)
                case "c": window?.windowController?.perform(NSSelectorFromString("actionCycleLook:"), with: nil)
                case "n": window?.windowController?.perform(NSSelectorFromString("actionNextComic:"), with: nil)
                case "p": window?.windowController?.perform(NSSelectorFromString("actionPreviousComic:"), with: nil)
                case "s": window?.windowController?.perform(NSSelectorFromString("actionToggleStatusBar:"), with: nil)
                case "?", "/": showsHelp = true
                case ",": window?.windowController?.perform(NSSelectorFromString("actionPreviousPage:"), with: nil)
                case ".": window?.windowController?.perform(NSSelectorFromString("actionNextPage:"), with: nil)
                default:
                    super.keyDown(with: event)
                }
            }
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isEditingPanels ? .crosshair : .arrow)
    }
}
