import AppKit
import ComicReaderCore

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Thin status strip at the bottom of the window.
final class StatusBarView: NSView {
    let label = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = NSColor(calibratedWhite: 0.75, alpha: 1)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 12, y: (bounds.height - 15) / 2, width: bounds.width - 24, height: 15)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        label.frame = CGRect(x: 12, y: (newSize.height - 15) / 2, width: newSize.width - 24, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(calibratedWhite: 0.12, alpha: 1).cgColor)
        ctx.fill(bounds)
        ctx.setFillColor(NSColor(calibratedWhite: 1, alpha: 0.10).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1))
    }
}

final class ReaderWindowController: NSWindowController, NSWindowDelegate, ReaderViewDelegate {
    private let container = FlippedView(frame: .zero)
    private let readerView = ReaderView(frame: .zero)
    private let statusBar = StatusBarView(frame: .zero)
    private let statusHeight: CGFloat = 24

    private var book: ComicBook?
    private var state = BookState()
    private var stateKey = ""
    private var pageIndex = 0
    private var mode: ViewMode = .fitPage
    private var isSpread = false
    private var currentPanels: [PanelRect] = []
    private var panelIndex = -1
    private var isEditingPanels = false
    /// Surround follows the page's paper colour (CDisplay behaviour); toggle with B.
    private var adaptiveBackground = true

    /// Detected panels per page (page index of the book -> panels in that page's own coordinates).
    private var detectionCache: [Int: [PanelRect]] = [:]
    /// Which page indices are currently on screen.
    private var shownPages: [Int] = []
    /// Incremented on every page request so late async loads are discarded.
    private var loadToken = 0
    /// When set, the next applied page starts focused on its first panel.
    private var pendingGuidedFirstPanel = false

    // MARK: Init

    init() {
        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1120, height: 920),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1)
        win.minSize = CGSize(width: 560, height: 420)
        win.tabbingMode = .disallowed
        super.init(window: win)
        win.delegate = self
        win.center()

        container.frame = win.contentView?.bounds ?? .zero
        container.autoresizingMask = [.width, .height]
        container.autoresizesSubviews = true
        win.contentView = container

        readerView.frame = CGRect(x: 0, y: 0, width: container.bounds.width,
                                  height: container.bounds.height - statusHeight)
        readerView.autoresizingMask = [.width, .height]
        readerView.delegate = self
        container.addSubview(readerView)

        statusBar.frame = CGRect(x: 0, y: container.bounds.height - statusHeight,
                                 width: container.bounds.width, height: statusHeight)
        statusBar.autoresizingMask = [.width, .minYMargin]
        container.addSubview(statusBar)
        layoutStatusBar()
    }

    /// Give the strip's space to the page when it is hidden.
    private func layoutStatusBar() {
        statusBar.isHidden = UserDefaults.standard.bool(forKey: "hideStatusBar")
        readerView.frame = CGRect(x: 0, y: 0, width: container.bounds.width,
                                  height: container.bounds.height - (statusBar.isHidden ? 0 : statusHeight))
    }

    @objc func actionToggleStatusBar(_ sender: Any?) {
        UserDefaults.standard.set(!statusBar.isHidden, forKey: "hideStatusBar")
        layoutStatusBar()
        if book != nil { applyModeCamera(animated: false) }
        window?.makeFirstResponder(readerView)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: Opening

    func open(url: URL) {
        do {
            show(try ComicBook(url: url), key: PanelStore.key(for: url), state: PanelStore.shared.load(forBook: url))
        } catch {
            let a = NSAlert(error: error)
            a.messageText = "Could not open comic"
            a.informativeText = "\(url.lastPathComponent)\n\n\(error.localizedDescription)"
            a.runModal()
        }
    }

    /// `keepingView` carries the view mode and two-page setting over from the comic just read.
    private func show(_ b: ComicBook, key: String, state saved: BookState, keepingView: Bool = false) {
        let url = b.url
        if isEditingPanels { togglePanelEditor(force: false) }
        openToken += 1
        beside = nil
        atEnd = false
        readerView.hideMessage()
        self.book = b
        self.stateKey = key
        self.state = saved
        // Look and reading direction belong to the folder, so a series is set up once.
        self.folder = url.deletingLastPathComponent().standardizedFileURL.path
        if let rtl = folderSetting("rtl") as? Bool { state.direction = rtl ? .rightToLeft : .leftToRight }
        self.look = PageLook(rawValue: folderSetting("look") as? Int ?? 0) ?? .original
        readerView.isRightToLeft = state.direction == .rightToLeft
        self.pageIndex = min(max(state.lastPage, 0), b.pageCount - 1)
        self.detectionCache.removeAll()
        if keepingView {
            pendingGuidedFirstPanel = mode == .guided
        } else {
            self.mode = .fitPage
            self.isSpread = false
        }
        window?.title = b.displayName
        window?.representedURL = url
        showPages(animated: false)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(readerView)
        prefetchNeighbors()
        let token = openToken
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = neighbours(of: url)
            DispatchQueue.main.async { if let self, token == self.openToken { self.beside = found } }
        }
    }

    // MARK: Next and previous comic

    /// The comics either side of this one in its folder; nil until a slow share has answered.
    private var beside: (previous: URL?, next: URL?)?
    private var openToken = 0
    /// The end card is up: one more step forward opens the next comic.
    private var atEnd = false

    private func hideEndCard() {
        guard atEnd else { return }
        atEnd = false
        readerView.hideMessage()
    }

    /// Stepping past the last page: say what comes next, and open it on the following step.
    private func stepPastEnd() {
        guard let beside else { return }
        let event = NSApp.currentEvent
        let deliberate = event?.type != .scrollWheel && !(event?.type == .keyDown && event?.isARepeat == true)
        if atEnd {
            // Scrolling on, or a held key, must not run into the next comic.
            if deliberate, beside.next != nil { actionNextComic(nil) }
            return
        }
        atEnd = true
        if let next = beside.next {
            readerView.showMessage("Next: " + next.deletingPathExtension().lastPathComponent,
                                   detail: "Once more to open it", stays: true)
        } else {
            readerView.showMessage("The end", detail: "This is the last comic in its folder", stays: true)
        }
    }

    @objc func actionNextComic(_ sender: Any?) { openBeside(beside?.next, orSay: "This is the last comic in its folder") }
    @objc func actionPreviousComic(_ sender: Any?) { openBeside(beside?.previous, orSay: "This is the first comic in its folder") }

    private func openBeside(_ url: URL?, orSay nothing: String) {
        guard book != nil else { return }
        atEnd = false
        guard let url else { return readerView.showMessage(beside == nil ? "Still looking in the folder…" : nothing) }
        let name = url.deletingPathExtension().lastPathComponent
        readerView.showMessage(name, detail: "Opening…", stays: true)
        openToken += 1
        let token = openToken
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try ComicBook(url: url) }
            let key = PanelStore.key(for: url)
            var saved = PanelStore.shared.load(forBook: url)
            DispatchQueue.main.async {
                guard let self, token == self.openToken else { return }
                switch result {
                case .success(let b):
                    // A comic already read to the end starts again from its cover.
                    if saved.lastPage >= b.pageCount - 1 { saved.lastPage = 0 }
                    self.show(b, key: key, state: saved, keepingView: true)
                    self.readerView.showMessage(name)
                case .failure(let error):
                    self.readerView.showMessage("Can't open " + name, detail: error.localizedDescription, stays: true)
                    // Step over it next time instead of stopping here for good.
                    let forward = url == self.beside?.next
                    DispatchQueue.global(qos: .utility).async {
                        let past = neighbours(of: url)
                        DispatchQueue.main.async {
                            guard token == self.openToken else { return }
                            if forward { self.beside?.next = past.next } else { self.beside?.previous = past.previous }
                        }
                    }
                }
            }
        }
    }

    // MARK: Settings kept for each folder

    private var folder = ""
    private var look = PageLook.original

    private func folderSetting(_ name: String) -> Any? {
        (UserDefaults.standard.dictionary(forKey: "folders")?[folder] as? [String: Any])?[name]
    }

    private func setFolderSetting(_ name: String, _ value: Any) {
        var all = UserDefaults.standard.dictionary(forKey: "folders") ?? [:]
        var mine = all[folder] as? [String: Any] ?? [:]
        mine[name] = value
        all[folder] = mine
        UserDefaults.standard.set(all, forKey: "folders")
    }

    /// Next look for the page, staying exactly where the reader is on it.
    @objc func actionCycleLook(_ sender: Any?) {
        guard let book = book, !shownPages.isEmpty else { return }
        atEnd = false
        look = look.next
        setFolderSetting("look", look.rawValue)
        readerView.showMessage(look.name)
        updateStatus()
        let (pages, maxPixel, look, token) = (shownPages, displayMaxPixel(), look, loadToken)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let images = pages.compactMap { try? book.image(at: $0, maxPixel: maxPixel, look: look) }
            let composite = images.count == 1 ? images[0] : ReaderWindowController.compose(images)
            DispatchQueue.main.async {
                guard let self, token == self.loadToken, look == self.look, images.count == pages.count,
                      let composite else { return }
                self.readerView.image = composite
                if self.adaptiveBackground, let c = BackgroundSampler.surround(of: images) {
                    self.readerView.setBackground(c, animated: true)
                }
                self.prefetchNeighbors()
            }
        }
    }

    // MARK: Page composition

    /// Pages to render for the current pageIndex given spread state.
    private func pagesForDisplay() -> [Int] {
        guard let book = book else { return [] }
        if isSpread, !isEditingPanels {
            // The cover always shows alone, then pairs: 2-3, 4-5, ...
            if pageIndex == 0 { return [0] }
            var pages = [pageIndex]
            if pageIndex + 1 < book.pageCount { pages.append(pageIndex + 1) }
            return pages
        }
        return [pageIndex]
    }

    /// Long edge (px) used when decoding pages for display.
    private func displayMaxPixel() -> Int {
        let b = readerView.bounds
        let scale = window?.backingScaleFactor ?? 2
        return max(1400, Int(max(b.width, b.height) * scale * 1.4))
    }

    /// Decode pages off the main thread, then apply them on main. A generation token
    /// discards results that arrive after the reader has moved on.
    private func showPages(animated: Bool) {
        guard let book = book else { return }
        guard pageIndex >= 0, pageIndex < book.pageCount else { return }
        hideEndCard()
        let pages = pagesForDisplay()
        let maxPixel = displayMaxPixel()
        loadToken += 1
        let token = loadToken, look = look

        if !pages.allSatisfy({ book.isDisplayCached(at: $0, maxPixel: maxPixel, look: look) }) {
            statusBar.label.stringValue = "Loading page \(pages.first.map { $0 + 1 } ?? 1)…"
        }

        let undetected = pages.filter { detectionCache[$0] == nil && !state.editedPages.contains($0) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var images: [CGImage] = []
            var failure: String?
            for p in pages {
                do { images.append(try book.image(at: p, maxPixel: maxPixel, look: look)) }
                catch { failure = error.localizedDescription; break }
            }
            // Finding panels takes about a tenth of a second, so never on the main thread.
            var found: [Int: [PanelRect]] = [:]
            for p in undetected {
                if let plain = try? book.image(at: p, maxPixel: maxPixel) { found[p] = PanelDetector.detect(in: plain) }
            }
            DispatchQueue.main.async {
                guard let self, token == self.loadToken else { return }
                self.detectionCache.merge(found) { old, _ in old }
                if let failure {
                    self.statusBar.label.stringValue = "Failed to load page: \(failure)"
                    return
                }
                guard images.count == pages.count else { return }
                // A right-to-left spread has its first page on the right.
                let flip = self.state.direction == .rightToLeft
                self.apply(pages: flip ? pages.reversed() : pages, images: flip ? images.reversed() : images, animated: animated)
            }
        }
    }

    private func apply(pages: [Int], images: [CGImage], animated: Bool) {
        shownPages = pages

        // Build the on-screen image (composite when showing a spread).
        let composite: CGImage?
        if images.count == 1 {
            composite = images[0]
        } else {
            composite = ReaderWindowController.compose(images)
        }
        guard let img = composite else {
            statusBar.label.stringValue = "Failed to compose page"
            return
        }

        // Panels: detect per page, then remap into composite coordinates.
        var panels: [PanelRect] = []
        if images.count == 1 {
            panels = panelsForPage(pages[0], image: images[0])
        } else {
            let totalW = Double(images.reduce(0) { $0 + $1.width })
            let maxH = Double(images.map { $0.height }.max() ?? 1)
            var xCursor = 0.0, byPage: [[PanelRect]] = []
            for (i, page) in pages.enumerated() {
                let w = Double(images[i].width), h = Double(images[i].height)
                let local = panelsForPage(page, image: images[i])
                byPage.append(local.map { p in
                    PanelRect(x: (xCursor + p.x * w) / totalW, y: (p.y * h) / maxH,
                              w: (p.w * w) / totalW, h: (p.h * h) / maxH)
                })
                xCursor += w
            }
            // One whole page, then the other.
            panels = (state.direction == .rightToLeft ? byPage.reversed() : byPage).flatMap { $0 }
        }

        // Carry the page's own border colour on around it.
        if adaptiveBackground, let c = BackgroundSampler.surround(of: images) {
            readerView.setBackground(c, animated: animated)
        }

        currentPanels = panels
        panelIndex = pendingGuidedFirstPanel ? (panels.isEmpty ? -1 : 0) : -1
        pendingGuidedFirstPanel = false
        readerView.panels = panels
        readerView.currentPanelIndex = panelIndex
        readerView.pageSize = CGSize(width: img.width, height: img.height)
        readerView.image = img

        applyModeCamera(animated: animated)
        updateStatus()
        saveState()
    }

    /// Panels for one page: manual edits win, otherwise detect and cache.
    private func panelsForPage(_ index: Int, image: CGImage) -> [PanelRect] {
        if let edited = state.panels[String(index)], state.editedPages.contains(index) {
            return PanelDetector.readingOrder(edited, direction: state.direction)
        }
        if let cached = detectionCache[index] {
            return PanelDetector.readingOrder(cached, direction: state.direction)
        }
        let detected = PanelDetector.detect(in: image, direction: state.direction)
        detectionCache[index] = detected
        return detected
    }

    private static func compose(_ images: [CGImage]) -> CGImage? {
        let totalW = images.reduce(0) { $0 + $1.width }
        let maxH = images.map { $0.height }.max() ?? 0
        guard totalW > 0, maxH > 0,
              let ctx = CGContext(data: nil, width: totalW, height: maxH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Shows only where one page of a spread is shorter than the other.
        let fill = BackgroundSampler.surround(of: images) ?? BackgroundSampler.Color(r: 0, g: 0, b: 0)
        ctx.setFillColor(fill.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: maxH))
        var x = 0
        for img in images {
            ctx.draw(img, in: CGRect(x: x, y: maxH - img.height, width: img.width, height: img.height))
            x += img.width
        }
        return ctx.makeImage()
    }

    // MARK: Camera per mode

    /// Darken everything but the current panel, unless the panel is the whole page.
    private func updateSpotlight() {
        let on = mode == .guided && currentPanels.count > 1 && currentPanels.indices.contains(panelIndex)
        readerView.spotlight = on ? currentPanels[panelIndex] : nil
    }

    private func applyModeCamera(animated: Bool) {
        var cam = readerView.camera
        cam.pageSize = readerView.pageSize
        cam.viewSize = readerView.bounds.size
        switch mode {
        case .fitPage:
            cam.fitPage()
        case .fitWidth:
            cam.fitWidth(topAligned: true)
        case .guided:
            if !currentPanels.isEmpty {
                panelIndex = max(0, min(panelIndex < 0 ? 0 : panelIndex, currentPanels.count - 1))
                cam.fit(panel: currentPanels[panelIndex])
                readerView.currentPanelIndex = panelIndex
            } else {
                cam.fitPage()
            }
        case .scroll:
            cam.fitWidth(topAligned: true)
        }
        updateSpotlight()
        readerView.setCamera(cam, animated: animated)
    }

    private func stepGuided(_ delta: Int) {
        guard mode == .guided else { return }
        guard !currentPanels.isEmpty else { return }
        let target = panelIndex + delta
        if target < 0 {
            // Leave the page backwards.
            if pageIndex > 0 {
                pageIndex -= 1
                showPages(animated: false)
                panelIndex = currentPanels.count - 1
                var cam = readerView.camera
                if panelIndex >= 0, panelIndex < currentPanels.count {
                    cam.fit(panel: currentPanels[panelIndex])
                }
                readerView.currentPanelIndex = panelIndex
                updateSpotlight()
                readerView.setCamera(cam, animated: true)
                updateStatus()
                prefetchNeighbors()
            }
            return
        }
        if target >= currentPanels.count {
            advancePage(1)
            return
        }
        panelIndex = target
        readerView.currentPanelIndex = panelIndex
        var cam = readerView.camera
        cam.pageSize = readerView.pageSize
        cam.viewSize = readerView.bounds.size
        cam.fit(panel: currentPanels[panelIndex])
        updateSpotlight()
        readerView.setCamera(cam, animated: true)
        updateStatus()
    }

    private func stepScroll(_ delta: Int) {
        var cam = readerView.camera
        cam.pageSize = readerView.pageSize
        cam.viewSize = readerView.bounds.size
        // Move by ~85% of a viewport height, in page pixels.
        let stepPagePixels = readerView.bounds.height * 0.85 / cam.scale
        let dy = CGFloat(delta) * stepPagePixels
        if delta > 0 && cam.isAtBottom {
            advancePage(1)
            return
        }
        if delta < 0 && cam.isAtTop {
            advancePage(-1)
            return
        }
        cam.center.y += dy
        cam.clamp()
        readerView.setCamera(cam, animated: true)
        updateStatus()
    }

    private func advancePage(_ delta: Int) {
        guard let book = book else { return }
        var next: Int
        if isSpread && !isEditingPanels {
            // Cover alone, then pairs: 0 -> 1 -> 3 -> 5 and back 3 -> 1 -> 0.
            if delta > 0 {
                next = pageIndex == 0 ? 1 : pageIndex + 2
            } else {
                next = pageIndex <= 1 ? 0 : pageIndex - 2
            }
        } else {
            next = pageIndex + delta
        }
        if next < 0 { next = 0 }
        if next >= book.pageCount {
            // Already at the last page: in scroll mode, drop to the bottom edge.
            if mode == .scroll, delta > 0 {
                var cam = readerView.camera
                cam.pageSize = readerView.pageSize
                cam.viewSize = readerView.bounds.size
                cam.center.y = readerView.pageSize.height
                cam.clamp()
                readerView.setCamera(cam, animated: true)
            }
            stepPastEnd()
            return
        }
        hideEndCard()
        if next == pageIndex { return }
        pageIndex = next
        pendingGuidedFirstPanel = (mode == .guided)
        showPages(animated: true)
        predecode(for: next, maxPixel: displayMaxPixel())
        updateStatus()
    }

    private func prefetchNeighbors() {
        predecode(for: pageIndex, maxPixel: displayMaxPixel())
    }

    /// Warm the display cache for the neighbours of `index` so page turns feel instant.
    private func predecode(for index: Int, maxPixel: Int) {
        guard let book = book else { return }
        let strideBy = isSpread && !isEditingPanels ? 2 : 1
        let targets = [index + strideBy, index + strideBy * 2, index - strideBy]
            .filter { $0 >= 0 && $0 < book.pageCount
                && (!book.isDisplayCached(at: $0, maxPixel: maxPixel, look: look) || detectionCache[$0] == nil) }
        guard !targets.isEmpty else { return }
        let undetected = targets.filter { detectionCache[$0] == nil && !state.editedPages.contains($0) }
        let chosen = look
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for t in targets {
                _ = try? book.image(at: t, maxPixel: maxPixel, look: chosen)
                guard undetected.contains(t), let image = try? book.image(at: t, maxPixel: maxPixel) else { continue }
                let panels = PanelDetector.detect(in: image)
                DispatchQueue.main.async {
                    // The reader may have moved on to another comic meanwhile.
                    guard let self, self.book === book, self.detectionCache[t] == nil else { return }
                    self.detectionCache[t] = panels
                }
            }
        }
    }

    // MARK: Status + persistence

    private func updateStatus() {
        guard let book = book else { return }
        var parts: [String] = []
        parts.append("Page \(pageIndex + 1)/\(book.pageCount)")
        let modeName: String
        switch mode {
        case .fitPage: modeName = "Fit Page"
        case .fitWidth: modeName = "Fit Width"
        case .guided: modeName = "Guided"
        case .scroll: modeName = "Scroll"
        }
        switch mode {
        case .guided:
            parts.append("Panel \(max(panelIndex, 0) + 1)/\(max(currentPanels.count, 0))")
        default:
            parts.append("\(currentPanels.count) panels")
        }
        parts.append(modeName)
        if look != .original { parts.append(look.name) }
        if isSpread { parts.append("Spread") }
        if state.direction == .rightToLeft { parts.append("R→L") }
        if isEditingPanels { parts.append("PANEL EDITOR — drag to add, click to select, ⌫ deletes, R re-detects") }
        statusBar.label.stringValue = parts.joined(separator: "  ·  ")
        window?.title = "\(book.displayName) — \(pageIndex + 1)/\(book.pageCount)"
    }

    private func saveState() {
        guard book != nil else { return }
        state.lastPage = pageIndex
        PanelStore.shared.save(state, key: stateKey)
    }

    // MARK: ReaderViewDelegate

    func readerViewDidRequestNext(_ view: ReaderView) {
        switch mode {
        case .guided: stepGuided(1)
        case .scroll: stepScroll(1)
        default: advancePage(1)
        }
    }

    func readerViewDidRequestPrevious(_ view: ReaderView) {
        // Stepping back from the end card just puts it away.
        if atEnd { return hideEndCard() }
        switch mode {
        case .guided: stepGuided(-1)
        case .scroll: stepScroll(-1)
        default: advancePage(-1)
        }
    }

    func readerView(_ view: ReaderView, didClickAt point: CGPoint, canvasSize: CGSize, clickCount: Int) {
        if clickCount >= 2 {
            // Double-click: jump in/out of guided mode at the clicked point.
            if mode == .guided {
                setMode(.fitPage)
            } else {
                // Pick the panel under the cursor if any.
                let pagePoint = view.camera.pagePoint(forViewPoint: point)
                let nx = pagePoint.x / max(view.pageSize.width, 1)
                let ny = pagePoint.y / max(view.pageSize.height, 1)
                if let idx = currentPanels.firstIndex(where: { p in
                    nx >= p.x && nx <= p.maxX && ny >= p.y && ny <= p.maxY
                }) {
                    panelIndex = idx
                }
                setMode(.guided)
            }
            return
        }
        let leftZone = canvasSize.width * 0.25
        if (point.x < leftZone) != view.isRightToLeft {
            readerViewDidRequestPrevious(view)
        } else {
            readerViewDidRequestNext(view)
        }
    }

    func readerViewDidStartInteraction(_ view: ReaderView) {
        // Free pan/zoom ends any guided-panel focus.
        if mode == .guided {
            readerView.currentPanelIndex = panelIndex
        }
    }

    func readerView(_ view: ReaderView, didEditPanels panels: [PanelRect]) {
        guard let idx = shownPages.first, shownPages.count == 1 else { return }
        state.panels[String(idx)] = panels
        state.editedPages.insert(idx)
        detectionCache[idx] = panels
        currentPanels = PanelDetector.readingOrder(panels, direction: state.direction)
        view.panels = currentPanels
        saveState()
        updateStatus()
    }

    func readerViewDidRequestAutoDetect(_ view: ReaderView) {
        guard let idx = shownPages.first, shownPages.count == 1 else { return }
        state.editedPages.remove(idx)
        state.panels[String(idx)] = nil
        detectionCache[idx] = nil
        guard let img = view.image else { return }
        let detected = PanelDetector.detect(in: img, direction: state.direction)
        detectionCache[idx] = detected
        currentPanels = detected
        view.panels = detected
        saveState()
        updateStatus()
    }

    // MARK: Menu actions

    private func setMode(_ m: ViewMode) {
        hideEndCard()
        if m == .guided && isEditingPanels { togglePanelEditor(force: false) }
        mode = m
        applyModeCamera(animated: true)
        updateStatus()
        window?.makeFirstResponder(readerView)
    }

    @objc func actionFitPage(_ sender: Any?) { setMode(.fitPage) }
    @objc func actionFitWidth(_ sender: Any?) { setMode(.fitWidth) }
    @objc func actionGuidedMode(_ sender: Any?) { setMode(.guided) }
    @objc func actionScrollMode(_ sender: Any?) { setMode(.scroll) }

    @objc func actionNextPage(_ sender: Any?) { readerViewDidRequestNext(readerView) }
    @objc func actionPreviousPage(_ sender: Any?) { readerViewDidRequestPrevious(readerView) }

    @objc func actionFirstPage(_ sender: Any?) {
        guard let book = book else { return }
        pageIndex = 0
        _ = book
        showPages(animated: false)
    }

    @objc func actionLastPage(_ sender: Any?) {
        guard let book = book else { return }
        pageIndex = max(0, book.pageCount - 1)
        showPages(animated: false)
    }

    @objc func actionGoToPage(_ sender: Any?) {
        guard let book = book else { return }
        let alert = NSAlert()
        alert.messageText = "Go to page"
        alert.informativeText = "Enter a page number between 1 and \(book.pageCount)."
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 160, height: 24))
        field.stringValue = "\(pageIndex + 1)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let n = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) ?? (pageIndex + 1)
            pageIndex = min(max(n - 1, 0), book.pageCount - 1)
            showPages(animated: false)
        }
        window?.makeFirstResponder(readerView)
    }

    @objc func actionZoomIn(_ sender: Any?) {
        let anchor = CGPoint(x: readerView.bounds.midX, y: readerView.bounds.midY)
        readerView.stopAnimation()
        var cam = readerView.camera
        cam.zoom(by: 1.25, around: anchor)
        readerView.setCamera(cam, animated: false)
    }

    @objc func actionZoomOut(_ sender: Any?) {
        let anchor = CGPoint(x: readerView.bounds.midX, y: readerView.bounds.midY)
        readerView.stopAnimation()
        var cam = readerView.camera
        cam.zoom(by: 1 / 1.25, around: anchor)
        readerView.setCamera(cam, animated: false)
    }

    @objc func actionResetZoom(_ sender: Any?) {
        applyModeCamera(animated: true)
    }

    @objc func actionToggleSpread(_ sender: Any?) {
        if isEditingPanels { return }
        isSpread.toggle()
        showPages(animated: false)
    }

    @objc func actionToggleDirection(_ sender: Any?) {
        state.direction = state.direction == .leftToRight ? .rightToLeft : .leftToRight
        atEnd = false
        setFolderSetting("rtl", state.direction == .rightToLeft)
        readerView.isRightToLeft = state.direction == .rightToLeft
        readerView.showMessage(readerView.isRightToLeft ? "Manga: right to left" : "Left to right")
        // Start the page again in the new order.
        pendingGuidedFirstPanel = mode == .guided
        showPages(animated: false)
        saveState()
        updateStatus()
    }

    @objc func actionToggleFullScreen(_ sender: Any?) {
        window?.toggleFullScreen(nil)
    }

    @objc func actionToggleAdaptiveBackground(_ sender: Any?) {
        adaptiveBackground.toggle()
        if adaptiveBackground {
            sampleBackgroundForCurrentPage()
        } else {
            readerView.setBackground(ReaderView.plainBackground, animated: true)
        }
        updateStatus()
        window?.makeFirstResponder(readerView)
    }

    /// Re-sample the surround for what is currently on screen.
    private func sampleBackgroundForCurrentPage() {
        guard let book = book else { return }
        let maxPixel = displayMaxPixel()
        let images = shownPages.compactMap { try? book.image(at: $0, maxPixel: maxPixel, look: look) }
        if let c = BackgroundSampler.surround(of: images) { readerView.setBackground(c, animated: true) }
    }

    @objc func actionShowControls(_ sender: Any?) {
        readerView.showsHelp.toggle()
        window?.makeFirstResponder(readerView)
    }

    @objc func actionTogglePanelEditor(_ sender: Any?) {
        togglePanelEditor(force: !isEditingPanels)
    }

    private func togglePanelEditor(force: Bool) {
        guard isEditingPanels != force else { return }
        if force {
            if isSpread { isSpread = false; showPages(animated: false) }
            mode = .fitPage
            applyModeCamera(animated: false)
        }
        isEditingPanels = force
        readerView.isEditingPanels = force
        readerView.showsPanelGuides = force
        updateStatus()
        window?.makeFirstResponder(readerView)
    }

    // MARK: Diagnostics

    /// One-line snapshot of reader state, used by the autoplay self-test.
    func debugState() -> String {
        let cam = readerView.camera
        let modeName: String
        switch mode {
        case .fitPage: modeName = "fitPage"
        case .fitWidth: modeName = "fitWidth"
        case .guided: modeName = "guided"
        case .scroll: modeName = "scroll"
        }
        let pct = cam.fitScale > 0 ? cam.scale / cam.fitScale : 0
        return String(
            format: "page %d/%d shown=%@ mode=%@ panel=%d/%d panels=%d scale=%.3f (%.2fx fit) center=(%.0f,%.0f) pageSize=%.0fx%.0f view=%.0fx%.0f spread=%@ editing=%@",
            pageIndex + 1, book?.pageCount ?? 0, "\(shownPages.map { String($0 + 1) }.joined(separator: "+"))",
            modeName, panelIndex + 1, currentPanels.count, currentPanels.count,
            cam.scale, pct, cam.center.x, cam.center.y,
            readerView.pageSize.width, readerView.pageSize.height,
            readerView.bounds.width, readerView.bounds.height,
            isSpread ? "on" : "off", isEditingPanels ? "on" : "off"
        ) + String(format: " bg=(%.2f,%.2f,%.2f) adaptive=%@", readerView.currentBackground.r,
                   readerView.currentBackground.g, readerView.currentBackground.b,
                   adaptiveBackground ? "on" : "off")
          + " firstResponder=\(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") keyWindow=\(window?.isKeyWindow == true)"
    }

    /// Inject a real keyDown event through the window so the responder chain
    /// (window -> first responder -> ReaderView.keyDown) is what gets exercised.
    func simulateKey(_ code: UInt16, _ chars: String) {
        guard let w = window,
              let ev = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: w.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code) else { return }
        w.sendEvent(ev)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        saveState()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The canvas should own the keyboard whenever the window is key, so arrow keys
        // and space always drive the reader instead of falling through to the window.
        if window?.firstResponder !== readerView {
            window?.makeFirstResponder(readerView)
        }
    }

    func windowDidResize(_ notification: Notification) {
        // Keep the camera legal and, in fit modes, re-fit so the page stays fitted.
        if mode == .fitPage || mode == .fitWidth {
            applyModeCamera(animated: false)
        } else {
            var cam = readerView.camera
            cam.viewSize = readerView.bounds.size
            cam.clamp()
            readerView.setCamera(cam, animated: false)
        }
    }
}
