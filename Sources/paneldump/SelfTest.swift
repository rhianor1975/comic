import CoreGraphics
import Foundation

import ComicReaderCore

/// Synthetic comic pages with known layout, used to score the panel detector.
/// Run with: paneldump --selftest
struct SynthLayout {
    let name: String
    /// Panel rects in normalized coordinates (top-left origin).
    let panels: [PanelRect]
    /// true = white paper gutter with black panel borders; false = black gutter, borderless art.
    let whiteGutter: Bool
    /// Add a little artwork "bleed" past panel edges in some layouts.
    let bleed: Bool
}

enum SelfTest {

    static func layouts() -> [SynthLayout] {
        func r(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> PanelRect { PanelRect(x: x, y: y, w: w, h: h) }
        var out: [SynthLayout] = []

        out.append(SynthLayout(name: "splash (1 panel)", panels: [r(0.03, 0.03, 0.94, 0.94)], whiteGutter: true, bleed: false))

        out.append(SynthLayout(name: "2x2 grid", panels: [
            r(0.03, 0.03, 0.455, 0.455), r(0.515, 0.03, 0.455, 0.455),
            r(0.03, 0.515, 0.455, 0.455), r(0.515, 0.515, 0.455, 0.455),
        ], whiteGutter: true, bleed: false))

        out.append(SynthLayout(name: "3 rows", panels: [
            r(0.03, 0.03, 0.94, 0.29), r(0.03, 0.355, 0.94, 0.29), r(0.03, 0.68, 0.94, 0.29),
        ], whiteGutter: true, bleed: false))

        // Classic: wide top, tall left spanning two rows, two stacked right, wide bottom.
        out.append(SynthLayout(name: "classic mixed", panels: [
            r(0.03, 0.03, 0.94, 0.24),
            r(0.03, 0.295, 0.44, 0.47),
            r(0.495, 0.295, 0.475, 0.22),
            r(0.495, 0.54, 0.475, 0.225),
            r(0.03, 0.79, 0.94, 0.18),
        ], whiteGutter: true, bleed: false))

        out.append(SynthLayout(name: "2x2 black gutter", panels: [
            r(0.04, 0.04, 0.45, 0.45), r(0.52, 0.04, 0.44, 0.45),
            r(0.04, 0.52, 0.45, 0.44), r(0.52, 0.52, 0.44, 0.44),
        ], whiteGutter: false, bleed: false))

        out.append(SynthLayout(name: "3 rows black gutter", panels: [
            r(0.05, 0.04, 0.9, 0.28), r(0.05, 0.36, 0.9, 0.28), r(0.05, 0.68, 0.9, 0.28),
        ], whiteGutter: false, bleed: false))

        out.append(SynthLayout(name: "6 panels (3x2)", panels: [
            r(0.03, 0.03, 0.29, 0.30), r(0.355, 0.03, 0.29, 0.30), r(0.68, 0.03, 0.29, 0.30),
            r(0.03, 0.36, 0.29, 0.30), r(0.355, 0.36, 0.29, 0.30), r(0.68, 0.36, 0.29, 0.30),
            r(0.03, 0.69, 0.94, 0.28),
        ], whiteGutter: true, bleed: false))

        out.append(SynthLayout(name: "tall panels", panels: [
            r(0.03, 0.03, 0.455, 0.6), r(0.515, 0.03, 0.455, 0.6), r(0.03, 0.66, 0.94, 0.31),
        ], whiteGutter: true, bleed: false))

        out.append(SynthLayout(name: "wide top + 4 below", panels: [
            r(0.03, 0.03, 0.94, 0.3),
            r(0.03, 0.355, 0.2, 0.3), r(0.26, 0.355, 0.2, 0.3),
            r(0.49, 0.355, 0.2, 0.3), r(0.72, 0.355, 0.25, 0.3),
            r(0.03, 0.69, 0.94, 0.28),
        ], whiteGutter: true, bleed: false))

        return out
    }

    static func makePage(layout: SynthLayout, size: CGSize = CGSize(width: 1280, height: 1900)) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Paper or night background.
        let bg = layout.whiteGutter ? CGColor(red: 0.97, green: 0.97, blue: 0.96, alpha: 1)
                                    : CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1)
        ctx.setFillColor(bg)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Deterministic pseudo-artwork: dense texture + a few big shapes, so panels have plenty of edges.
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Double {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return Double(seed % 100_000) / 100_000.0
        }

        for p in layout.panels {
            // Note: CGContext y axis is bottom-up; flip panel y for drawing.
            let rect = CGRect(x: p.x * Double(w),
                              y: Double(h) - (p.y + p.h) * Double(h),
                              width: p.w * Double(w), height: p.h * Double(h))
            // Panel background: mid-tone so both black and white artworks read as "content".
            ctx.setFillColor(CGColor(red: 0.35 + 0.4 * rnd(), green: 0.3 + 0.4 * rnd(), blue: 0.3 + 0.4 * rnd(), alpha: 1))
            ctx.fill(rect)
            // Texture: lots of small strokes.
            let count = Int(rect.width * rect.height / 2600)
            for _ in 0..<count {
                let x = rect.minX + rnd() * rect.width
                let y = rect.minY + rnd() * rect.height
                let lw = 2 + rnd() * 5
                ctx.setFillColor(CGColor(red: rnd() * 0.25, green: rnd() * 0.25, blue: rnd() * 0.25, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: lw * 3, height: lw))
            }
            if layout.whiteGutter || true {
                ctx.setStrokeColor(layout.whiteGutter
                    ? CGColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
                    : CGColor(red: 0.5, green: 0.5, blue: 0.55, alpha: 1))
                ctx.setLineWidth(layout.whiteGutter ? 4 : 2)
                ctx.stroke(rect.insetBy(dx: 1, dy: 1))
            }
        }
        return ctx.makeImage()
    }

    static func iou(_ a: PanelRect, _ b: PanelRect) -> Double {
        let x0 = max(a.x, b.x), y0 = max(a.y, b.y)
        let x1 = min(a.maxX, b.maxX), y1 = min(a.maxY, b.maxY)
        let inter = max(0, x1 - x0) * max(0, y1 - y0)
        let union = a.area + b.area - inter
        return union > 0 ? inter / union : 0
    }

    static func run() -> Bool {
        var allPass = true
        var totalExpected = 0
        var totalMatched = 0
        print("== panel detector self-test (synthetic pages, known ground truth) ==")
        for layout in layouts() {
            guard let img = makePage(layout: layout) else {
                print("  [FAIL] \(layout.name): could not render")
                allPass = false
                continue
            }
            let t = Date()
            let found = PanelDetector.detect(in: img)
            let ms = Date().timeIntervalSince(t) * 1000
            // Match each expected panel to the best-IoU found panel.
            var ious: [Double] = []
            for e in layout.panels {
                ious.append(found.map { iou(e, $0) }.max() ?? 0)
            }
            let ok = found.count == layout.panels.count && ious.allSatisfy { $0 > 0.85 }
            totalExpected += layout.panels.count
            totalMatched += ious.filter { $0 > 0.85 }.count
            if !ok { allPass = false }
            let minIoU = ious.min() ?? 0
            print(String(format: "  [%@] %-22@ expected=%@ found=%@ minIoU=%@ %.0fms",
                         ok ? "PASS" : "FAIL",
                         layout.name as NSString,
                         "\(layout.panels.count)" as NSString,
                         "\(found.count)" as NSString,
                         String(format: "%.2f", minIoU) as NSString,
                         ms))
            if !ok {
                for (i, e) in layout.panels.enumerated() {
                    print(String(format: "        expect %d: x=%.3f y=%.3f w=%.3f h=%.3f  bestIoU=%.2f%@",
                                 i + 1, e.x, e.y, e.w, e.h, ious[i],
                                 ious[i] < 0.85 ? "  <-- MISSED" : ""))
                }
                for (i, f) in found.enumerated() {
                    print(String(format: "        found  %d: x=%.3f y=%.3f w=%.3f h=%.3f",
                                 i + 1, f.x, f.y, f.w, f.h))
                }
            }
        }
        print("== adaptive background sampling ==")
        let bgOK = backgroundTest()
        allPass = allPass && bgOK

        print("== orientation (flipped-context drawing) ==")
        let orientOK = orientationTest()
        allPass = allPass && orientOK

        let pct = totalExpected > 0 ? Double(totalMatched) / Double(totalExpected) * 100 : 0
        print(String(format: "== %@  panels matched %d/%d (%.0f%%) ==",
                     allPass ? "ALL PASS" : "FAILURES", totalMatched, totalExpected, pct))
        return allPass
    }

    // MARK: - Camera invariants (the "zoom feel" contract)

    static func cameraTests() -> Bool {
        var failures: [String] = []
        func check(_ name: String, _ cond: Bool, _ detail: String = "") {
            if !cond { failures.append("\(name) \(detail)") }
            print("  [\(cond ? "PASS" : "FAIL")] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }

        let page = CGSize(width: 1440, height: 2200)
        let view = CGSize(width: 1120, height: 754)
        var cam = Camera(pageSize: page, viewSize: view)

        // Fit page: whole page visible, centered.
        cam.fitPage()
        let expectFit = min(view.width / page.width, view.height / page.height)
        check("fitPage scale", abs(cam.scale - expectFit) < 0.0001, String(format: "%.4f", cam.scale))
        check("fitPage centered", abs(cam.center.x - page.width / 2) < 0.01 && abs(cam.center.y - page.height / 2) < 0.01)
        let pr = cam.viewRect(forPageRect: CGRect(origin: .zero, size: page))
        check("fitPage page inside view", pr.minX >= -0.5 && pr.minY >= -0.5
              && pr.maxX <= view.width + 0.5 && pr.maxY <= view.height + 0.5)

        // Zoom around an anchor keeps the page point under the cursor fixed.
        let anchor = CGPoint(x: 320, y: 210)
        let before = cam.pagePoint(forViewPoint: anchor)
        cam.zoom(by: 1.7, around: anchor)
        let after = cam.pagePoint(forViewPoint: anchor)
        check("zoom anchors on cursor", abs(before.x - after.x) < 0.5 && abs(before.y - after.y) < 0.5,
              String(format: "drift=(%.2f,%.2f)", after.x - before.x, after.y - before.y))

        // Scale limits: cannot zoom out past fit, cannot exceed the max factor.
        cam.zoom(by: 1e-6, around: anchor)
        check("cannot zoom out past fit", abs(cam.scale - cam.fitScale) < 0.0001, String(format: "%.4f", cam.scale))
        cam.zoom(by: 1e6, around: anchor)
        check("zoom caps at max factor", cam.scale <= cam.fitScale * cam.maxZoomFactor + 0.001,
              String(format: "%.3f <= %.3f", cam.scale, cam.fitScale * cam.maxZoomFactor))

        // Panning is clamped: the viewport can never leave the page.
        cam.scale = cam.fitScale * 4
        cam.center = CGPoint(x: -99999, y: -99999)
        cam.clamp()
        check("pan clamps top-left", cam.center.x >= 0 && cam.center.y >= 0)
        cam.center = CGPoint(x: 99999, y: 99999)
        cam.clamp()
        let halfW = view.width / 2 / cam.scale, halfH = view.height / 2 / cam.scale
        check("pan clamps bottom-right",
              cam.center.x <= page.width - halfW + 0.01 && cam.center.y <= page.height - halfH + 0.01)

        // Panel fit: a panel fills the view (within the margin) without exceeding max zoom.
        var cam2 = Camera(pageSize: page, viewSize: view)
        let panel = PanelRect(x: 0.5, y: 0.5, w: 0.25, h: 0.25)
        cam2.fit(panel: panel, margin: 0.02)
        let px = panel.x * page.width, py = panel.y * page.height
        let pw = panel.w * page.width, ph = panel.h * page.height
        let wantSeed = min(view.width * 0.96 / pw, view.height * 0.96 / ph)
        check("panel fit scale", abs(cam2.scale - min(wantSeed, cam2.maxScale)) < 0.001,
              String(format: "%.4f", cam2.scale))
        let pv = cam2.viewRect(forPageRect: CGRect(x: px, y: py, width: pw, height: ph))
        check("panel fills view", pv.width <= view.width + 1 && pv.height <= view.height + 1
              && max(pv.width, pv.height) >= min(view.width, view.height) * 0.9,
              String(format: "panelView=%.0fx%.0f", pv.width, pv.height))

        // A full-page panel must not zoom in past fit-page.
        var cam3 = Camera(pageSize: page, viewSize: view)
        cam3.fit(panel: PanelRect(x: 0, y: 0, w: 1, h: 1))
        check("full-page panel == fitPage", abs(cam3.scale - cam3.fitScale) < 0.001)

        // Interpolation endpoints and monotonic scale.
        var a = Camera(pageSize: page, viewSize: view); a.fitPage()
        var b = Camera(pageSize: page, viewSize: view); b.fit(panel: panel)
        let t0 = Camera.interpolate(a, b, t: 0), t1 = Camera.interpolate(a, b, t: 1)
        check("interpolate t=0", abs(t0.scale - a.scale) < 0.0001 && abs(t0.center.y - a.center.y) < 0.01)
        check("interpolate t=1", abs(t1.scale - b.scale) < 0.0001 && abs(t1.center.y - b.center.y) < 0.01)
        var last = Camera.interpolate(a, b, t: 0).scale
        var monotonic = true
        for i in 1...10 {
            let s = Camera.interpolate(a, b, t: CGFloat(i) / 10).scale
            if s < last - 0.0001 { monotonic = false }
            last = s
        }
        check("interpolate scale monotonic", monotonic)

        // fitWidth: page width matches view width and the top edge is at the top.
        var cam4 = Camera(pageSize: page, viewSize: view)
        cam4.fitWidth(topAligned: true)
        check("fitWidth scale", abs(cam4.scale - view.width / page.width) < 0.0001)
        let top = cam4.pagePoint(forViewPoint: CGPoint(x: 0, y: 0))
        check("fitWidth top aligned", abs(top.y) < 1, String(format: "%.2f", top.y))

        if failures.isEmpty {
            print("== ALL CAMERA TESTS PASS ==")
            return true
        }
        print("== \(failures.count) CAMERA TEST FAILURE(S) ==")
        return false
    }

    // MARK: - Orientation (flipped-context drawing)

    /// Draws a marked bitmap through the same flipped-context path the reader view uses and
    /// checks the marks land where they should. Guards the "upside down pages" regression.
    static func orientationTest() -> Bool {
        let w = 40, h = 60
        // Source: white, black block top-left, mid-gray block bottom-right, white elsewhere.
        guard let srcCtx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // y-up context: "top" is maxY.
        srcCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        srcCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        srcCtx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        srcCtx.fill(CGRect(x: 0, y: h - 10, width: 10, height: 10))          // top-left
        srcCtx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        srcCtx.fill(CGRect(x: w - 10, y: 0, width: 10, height: 10))          // bottom-right
        guard let src = srcCtx.makeImage() else { return false }

        // Render through a flipped (y-down) context, exactly like an NSView with isFlipped.
        guard let outCtx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        outCtx.translateBy(x: 0, y: CGFloat(h))
        outCtx.scaleBy(x: 1, y: -1)   // the NSView-style flipped CTM
        drawImageInFlippedContext(src, in: CGRect(x: 0, y: 0, width: w, height: h), ctx: outCtx)
        guard let out = outCtx.makeImage() else { return false }

        // Read the result back top-down.
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let rc = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            rc.draw(out, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return false }
        func lum(_ x: Int, _ y: Int) -> Int {
            let i = (y * w + x) * 4
            return (Int(buf[i]) + Int(buf[i + 1]) + Int(buf[i + 2])) / 3
        }
        let topLeft = lum(4, 4)          // must be the black block
        let bottomRight = lum(w - 5, h - 5)  // must be the gray block
        let topRight = lum(w - 5, 4)     // must be white
        let bottomLeft = lum(4, h - 5)   // must be white
        let pass = topLeft < 30 && bottomRight > 100 && bottomRight < 160
            && topRight > 240 && bottomLeft > 240
        print(String(format: "  [%@] orientation: topLeft=%d (want ~0) bottomRight=%d (want ~128) topRight=%d bottomLeft=%d (want ~255)",
                     pass ? "PASS" : "FAIL", topLeft, bottomRight, topRight, bottomLeft))
        return pass
    }

    // MARK: - Adaptive background sampling

    static func backgroundTest() -> Bool {
        var ok = true
        typealias C = BackgroundSampler.Color
        // A border of one colour round mid-grey art, or art right to the edge.
        func page(_ border: C, art: C, margin: Int) -> CGImage {
            let ctx = CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(border.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
            // Stripes of different tones, so art has no one colour.
            for i in 0..<30 {
                let k = 0.6 + 0.8 * Double(i % 7) / 6
                ctx.setFillColor(CGColor(srgbRed: min(1, art.r * k), green: min(1, art.g * k), blue: min(1, art.b * k), alpha: 1))
                ctx.fill(CGRect(x: margin, y: max(margin, i * 10), width: 200 - margin * 2, height: min(10, max(0, 300 - margin - i * 10))))
            }
            return ctx.makeImage()!
        }
        let black = C(r: 0, g: 0, b: 0), white = C(r: 1, g: 1, b: 1), cream = C(r: 0.9, g: 0.87, b: 0.78)
        let mid = C(r: 0.5, g: 0.5, b: 0.5), night = C(r: 0.35, g: 0.1, b: 0.3), sky = C(r: 0.75, g: 0.8, b: 0.9)
        // Next and previous comic, in natural order, ignoring what is not a comic.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-next-\(UUID().uuidString)")
        for sub in ["", "Extras"] { try? FileManager.default.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true) }
        for f in ["Conan 10.cbr", "Conan 2.cbz", "conan 9.CBZ", "._Conan 2.cbz", "notes.txt"] {
            try? Data().write(to: dir.appendingPathComponent(f))
        }
        func beside(_ f: String) -> [String?] {
            let n = neighbours(of: dir.appendingPathComponent(f))
            return [n.previous?.lastPathComponent, n.next?.lastPathComponent]
        }
        let nextOK = beside("Conan 2.cbz") == [nil, "conan 9.CBZ"] && beside("conan 9.CBZ") == ["Conan 2.cbz", "Conan 10.cbr"]
            && beside("Conan 10.cbr") == ["conan 9.CBZ", nil]
        try? FileManager.default.removeItem(at: dir)
        if !nextOK { ok = false }
        print("  [\(nextOK ? "PASS" : "FAIL")] next and previous comic in the folder")
        // Real pages where a lower panel sticks out past the one above it (Bleach, One Piece).
        let orders: [(String, [[Double]])] = [
            ("stack on the left", [[0.488, 0.057, 0.454, 0.332], [0.065, 0.091, 0.438, 0.144], [0.063, 0.233, 0.458, 0.144],
                                   [0.063, 0.387, 0.877, 0.235], [0, 0.605, 0.94, 0.394]]),
            ("stack on the right", [[0.045, 0, 0.953, 0.352], [0.69, 0.38, 0.235, 0.231], [0.7, 0.642, 0.298, 0.357], [0.045, 0.381, 0.645, 0.618]]),
        ]
        for (name, boxes) in orders {
            let right = boxes.map { PanelRect(x: $0[0], y: $0[1], w: $0[2], h: $0[3]) }
            // The mirrored page, read left to right, must give the same order.
            let mirrored = right.map { PanelRect(x: 1 - $0.maxX, y: $0.y, w: $0.w, h: $0.h) }
            let pass = PanelDetector.readingOrder(right.reversed(), direction: .rightToLeft).map(\.y) == right.map(\.y)
                && PanelDetector.readingOrder(mirrored.reversed()).map(\.y) == right.map(\.y)
            if !pass { ok = false }
            print("  [\(pass ? "PASS" : "FAIL")] reading order, \(name)")
        }
        let old = page(C(r: 0.95, g: 0.88, b: 0.72), art: C(r: 0.25, g: 0.25, b: 0.25), margin: 40)
        for look in PageLook.allCases where look != .original {
            let c = BackgroundSampler.surround(of: [look.apply(to: old)]) ?? mid
            let pass = min(c.r, c.g, c.b) > 0.96
            if !pass { ok = false }
            print("  [\(pass ? "PASS" : "FAIL")] look \(look.name), yellowed paper turns white: " + String(format: "(%.2f,%.2f,%.2f)", c.r, c.g, c.b))
        }
        let cases: [(String, [CGImage], [C])] = [
            ("black page", [page(black, art: mid, margin: 12)], [black]),
            ("white page", [page(white, art: mid, margin: 12)], [white]),
            ("cream page", [page(cream, art: mid, margin: 12)], [cream]),
            ("dark art to the edge", [page(black, art: night, margin: 0)], [black]),
            ("light art to the edge", [page(black, art: sky, margin: 0)], [white]),
            ("black page beside a white one", [page(black, art: mid, margin: 12), page(white, art: mid, margin: 12)], [black, white]),
        ]
        for (name, pages, want) in cases {
            let got = BackgroundSampler.surround(of: pages) ?? mid
            let pass = want.contains { abs(got.r - $0.r) < 0.04 && abs(got.g - $0.g) < 0.04 && abs(got.b - $0.b) < 0.04 }
            if !pass { ok = false }
            print("  [\(pass ? "PASS" : "FAIL")] background, \(name): " + String(format: "(%.2f,%.2f,%.2f)", got.r, got.g, got.b))
        }
        return ok
    }
}
