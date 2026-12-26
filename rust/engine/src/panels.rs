//! Finds panels by looking for gutters. The same method and numbers as PanelDetector.swift, which has the reasons:
//! they were chosen on 106 hand-marked pages, so change them only with a comparison like that.
use crate::picture::Picture;

const PAPER_TOLERANCE: i32 = 45;
const BLACK_TOLERANCE: i32 = 30;
const WHITE_TOLERANCE: i32 = 55;
const LEANS: [f64; 13] = [0.0, 0.006, -0.006, 0.012, -0.012, 0.02, -0.02, 0.04, -0.04, 0.08, -0.08, 0.14, -0.14];
/// How far from a gutter line artwork must begin.
const REACH: usize = 12;
const MIN_SIDE: f64 = 0.055;
const MIN_SIDE_BLACK_ON_LIGHT: f64 = 0.12;
const MIN_SIDE_ON_DARK: f64 = 0.11;
const MIN_EDGE_LENGTH: f64 = 0.3;
const MARGIN_STRIP: f64 = 0.08;

/// Part of a page, 0 to 1 from the top left.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Panel { pub x: f64, pub y: f64, pub w: f64, pub h: f64 }
impl Panel {
    fn right(&self) -> f64 { self.x + self.w }
    fn bottom(&self) -> f64 { self.y + self.h }
}

pub fn find(p: &Picture, right_to_left: bool) -> Vec<Panel> {
    if p.w == 0 || p.h == 0 { return vec![] }
    let w = p.w.clamp(16, 600);
    let small = p.resized(w, (w * p.h / p.w).max(16));
    let mut f = Finder::new(&small);
    f.run();
    in_order(f.panels, right_to_left)
}

type Tone = [i32; 3];

fn near(p: &Picture, i: usize, t: Tone, by: i32) -> bool { (0..3).all(|c| (p.rgb[i * 3 + c] as i32 - t[c]).abs() < by) }

/// The commonest colour around the page edge, when it is light and covers a good part of it.
fn paper(p: &Picture) -> Option<Tone> {
    let (w, h, m) = (p.w, p.h, (p.w / 50).max(2));
    let edge: Vec<usize> = (0..w * h).filter(|i| { let (x, y) = (i % w, i / w); x < m || x >= w - m || y < m || y >= h - m }).collect();
    let mut bins = vec![0usize; 4096];
    for i in &edge { bins[(p.rgb[i * 3] as usize >> 4) * 256 + (p.rgb[i * 3 + 1] as usize >> 4) * 16 + (p.rgb[i * 3 + 2] as usize >> 4)] += 1 }
    let top = (0..4096).rev().max_by_key(|b| bins[*b])? as i32;
    let centre = [(top >> 8) * 16 + 8, (top >> 4 & 15) * 16 + 8, (top & 15) * 16 + 8];
    let (mut sum, mut n) = ([0i64; 3], 0i64);
    for i in &edge {
        if near(p, *i, centre, 24) { for c in 0..3 { sum[c] += p.rgb[i * 3 + c] as i64 } n += 1; }
    }
    if n * 4 <= edge.len() as i64 { return None }
    let t = [(sum[0] / n) as i32, (sum[1] / n) as i32, (sum[2] / n) as i32];
    (t.iter().sum::<i32>() > 330).then_some(t)
}

/// 1 where the page has this colour; with `joined`, only where it connects to the page edge.
fn mask(p: &Picture, t: Tone, by: i32, joined: bool) -> Vec<u8> {
    let (w, h) = (p.w, p.h);
    let all: Vec<u8> = (0..w * h).map(|i| near(p, i, t, by) as u8).collect();
    if !joined { return all }
    let mut out = vec![0u8; w * h];
    let mut stack = Vec::new();
    let mut visit = |i: usize, stack: &mut Vec<usize>| if all[i] == 1 && out[i] == 0 { out[i] = 1; stack.push(i) };
    for x in 0..w { visit(x, &mut stack); visit((h - 1) * w + x, &mut stack) }
    for y in 0..h { visit(y * w, &mut stack); visit(y * w + w - 1, &mut stack) }
    while let Some(i) = stack.pop() {
        let x = i % w;
        if x > 0 { visit(i - 1, &mut stack) }
        if x < w - 1 { visit(i + 1, &mut stack) }
        if i >= w { visit(i - w, &mut stack) }
        if i < w * (h - 1) { visit(i + w, &mut stack) }
    }
    out
}

/// A straight edge: position where the other axis is 0, and how much it leans.
#[derive(Clone, Copy)]
struct Line { at: f64, lean: f64 }
impl Line { fn value(&self, t: f64) -> f64 { self.at + self.lean * t } }

#[derive(Clone, Copy)]
struct Region { top: Line, bottom: Line, left: Line, right: Line }

#[derive(Clone, Copy, PartialEq)]
enum Kind { Paper, Black, Edge }

/// The same mask stored both ways round, so either scan is fast.
struct Gutter { rows: Vec<u8>, columns: Vec<u8>, kind: Kind }
impl Gutter {
    fn new(rows: Vec<u8>, w: usize, h: usize, kind: Kind) -> Gutter {
        let mut columns = vec![0u8; w * h];
        for y in 0..h { for x in 0..w { columns[x * h + y] = rows[y * w + x] } }
        Gutter { rows, columns, kind }
    }

    /// Where the picture changes abruptly: from above to below in `rows`, left to right in `columns`.
    fn edges(p: &Picture) -> Gutter {
        let (w, h) = (p.w, p.h);
        let (mut rows, mut columns) = (vec![0u8; w * h], vec![0u8; w * h]);
        let differ = |a: usize, b: usize| (0..3).any(|c| (p.rgb[a * 3 + c] as i32 - p.rgb[b * 3 + c] as i32).abs() > 40);
        for y in 1..h - 1 {
            for x in 1..w - 1 {
                let i = y * w + x;
                // Or a thin line unlike both its sides.
                if differ(i - w, i + w) || (differ(i, i - w) && differ(i, i + w)) { rows[i] = 1 }
                if differ(i - 1, i + 1) || (differ(i, i - 1) && differ(i, i + 1)) { columns[x * h + y] = 1 }
            }
        }
        Gutter { rows, columns, kind: Kind::Edge }
    }
}

struct Finder { w: usize, h: usize, gutters: Vec<Gutter>, light: bool, panels: Vec<Panel> }

impl Finder {
    fn new(p: &Picture) -> Finder {
        let (w, h) = (p.w, p.h);
        let tone = paper(p);
        let light = tone.map_or_else(|| mask(p, [250; 3], WHITE_TOLERANCE, false), |t| mask(p, t, PAPER_TOLERANCE, true));
        let mut gutters = vec![Gutter::new(light, w, h, Kind::Paper), Gutter::new(mask(p, [8; 3], BLACK_TOLERANCE, true), w, h, Kind::Black)];
        if tone.is_none() { gutters.push(Gutter::edges(p)) }
        Finder { w, h, gutters, light: tone.is_some(), panels: vec![] }
    }

    fn run(&mut self) {
        let l = |at: usize| Line { at: at as f64, lean: 0.0 };
        let all = Region { top: l(0), bottom: l(self.h - 1), left: l(0), right: l(self.w - 1) };
        let r = self.without_margins(self.trim(all));
        self.split(r, 0);
    }

    /// How much of a line across the region lies on gutter, 0 to 1.
    fn clear(&self, g: &Gutter, line: Line, across: bool, r: &Region) -> f64 {
        let (length, limit) = if across { (self.w, self.h as i64) } else { (self.h, self.w as i64) };
        let (from, to) = if across { (r.left, r.right) } else { (r.top, r.bottom) };
        let middle = line.value(length as f64 / 2.0);
        let a = (from.value(middle).ceil() as i64).max(0);
        let b = (to.value(middle) as i64).min(length as i64 - 1);
        if b <= a { return 0.0 }
        let (a, b) = (a as usize, b as usize);
        let m = if across { &g.rows } else { &g.columns };
        // Fixed point: this runs millions of times a page.
        let mut pos = ((line.value(a as f64) + 0.5) * 65536.0) as i64;
        let step = (line.lean * 65536.0) as i64;
        if step == 0 {
            let p = pos >> 16;
            if p < 0 || p >= limit { return 0.0 }
            let p = p as usize * length;
            let sum: u32 = m[p + a..=p + b].iter().map(|v| *v as u32).sum();
            return sum as f64 / (b - a + 1) as f64;
        }
        let (mut n, mut hits) = (0u32, 0u32);
        // Every other pixel is plenty for a leaning line.
        for t in (a..=b).step_by(2) {
            let p = pos >> 16;
            if p >= 0 && p < limit { n += 1; hits += m[p as usize * length + t] as u32 }
            pos += step * 2;
        }
        if n == 0 { 0.0 } else { hits as f64 / n as f64 }
    }

    /// Top and bottom of the region, or left and right, measured through its middle.
    fn extent(&self, r: &Region, across: bool) -> (f64, f64) {
        let (a, b, s, e, half) = if across { (r.top, r.bottom, r.left, r.right, self.h as f64 / 2.0) } else { (r.left, r.right, r.top, r.bottom, self.w as f64 / 2.0) };
        let middle = (s.value(half) + e.value(half)) / 2.0;
        (a.value(middle), b.value(middle))
    }

    fn middle(&self, r: &Region, across: bool) -> f64 { let (a, b) = self.extent(r, !across); (a + b) / 2.0 }

    /// Pull the edges in past any plain gutter.
    fn trim(&self, region: Region) -> Region {
        let mut r = region;
        for _ in 0..2 {
            for across in [true, false] {
                let ((a, b), c) = (self.extent(&r, across), self.middle(&r, across));
                let (first, last) = if across { (r.top.lean, r.bottom.lean) } else { (r.left.lean, r.right.lean) };
                let plain = |at: f64, lean: f64| self.gutters.iter().any(|g| g.kind != Kind::Edge && self.clear(g, Line { at: at - lean * c, lean }, across, &r) > 0.97);
                let (mut lo, mut hi) = (a, b);
                while lo < b - 4.0 && plain(lo, first) { lo += 1.0 }
                while hi > lo + 4.0 && plain(hi, last) { hi -= 1.0 }
                if across { r.top.at += lo - a; r.bottom.at += hi - b } else { r.left.at += lo - a; r.right.at += hi - b }
            }
        }
        r
    }

    /// Drop a running head or page number: a thin strip cut off by a completely clear line.
    fn without_margins(&self, region: Region) -> Region {
        let mut r = region;
        let ((a, b), strip) = (self.extent(&r, true), MARGIN_STRIP * self.h as f64);
        let empty = |y: f64| self.clear(&self.gutters[0], Line { at: y, lean: 0.0 }, true, &region) > 0.985;
        let mut y = a + strip;
        while y > a + 3.0 { if empty(y) { r.top.at = y; break } y -= 1.0 }
        let changed = r;
        let empty = |y: f64| self.clear(&self.gutters[0], Line { at: y, lean: 0.0 }, true, &changed) > 0.985;
        let mut y = b - strip;
        while y < b - 3.0 { if empty(y) { r.bottom.at = y; break } y += 1.0 }
        r
    }

    /// The clearest gutter through the region, if there is one.
    fn best_cut(&self, r: &Region) -> Option<(bool, Line)> {
        let mut best: Option<(f64, bool, Line)> = None;
        for across in [true, false] {
            let ((lo, hi), c) = (self.extent(r, across), self.middle(r, across));
            let size = if across { self.h } else { self.w } as f64;
            if hi - lo < MIN_SIDE * size * 2.0 { continue }
            let n = (hi - lo) as usize + 1;
            for lean in LEANS {
                // Leaning lines are only worth trying when no upright one is convincing.
                if lean != 0.0 && best.is_some_and(|b| b.0 > 1.1) { break }
                for g in &self.gutters {
                    let odd = g.kind == Kind::Black && self.light;
                    let need = size * if odd { MIN_SIDE_BLACK_ON_LIGHT } else if self.light || g.kind == Kind::Paper { MIN_SIDE } else if g.kind == Kind::Black { MIN_SIDE_ON_DARK } else { 0.12 };
                    if g.kind == Kind::Edge {
                        let (from, to) = self.extent(r, !across);
                        if to - from < MIN_EDGE_LENGTH * if across { self.w } else { self.h } as f64 { continue }
                    }
                    let f: Vec<f64> = (0..n).map(|i| self.clear(g, Line { at: lo + i as f64 - lean * c, lean }, across, r)).collect();
                    let mut start: Vec<usize> = (0..n).collect(); // the run of clear lines each one belongs to
                    let mut end = start.clone();
                    for i in 1..n { if f[i] >= 0.97 && f[i - 1] >= 0.97 { start[i] = start[i - 1] } }
                    for i in (0..n - 1).rev() { if f[i] >= 0.97 && f[i + 1] >= 0.97 { end[i] = end[i + 1] } }
                    for i in 0..n {
                        if (i as f64) < need || ((n - i) as f64) < need || f[i] < 0.4 { continue }
                        // Measure from the sides of the gutter, not its middle: some are very wide.
                        let (mut before, mut after) = (1f64, 1f64);
                        for d in 1..=REACH { before = before.min(f[start[i].saturating_sub(d)]); after = after.min(f[(end[i] + d).min(n - 1)]) }
                        let art = 1.0 - before.max(after); // artwork close along both sides
                        let mut edges = 0.0;
                        let good = match g.kind {
                            Kind::Paper => (f[i] >= 0.97 && art >= 0.45) || (f[i] >= 0.9 && art >= 0.62) || art >= 0.9,
                            Kind::Black => {
                                if !self.light && f[i] >= 0.9 { edges = straight_edges(&f, i) }
                                edges > 0.0 || (f[i] >= 0.9 && art >= if self.light { 0.62 } else { 0.6 })
                            }
                            Kind::Edge => f[i] >= 0.75 && art >= 0.4,
                        };
                        if !good { continue }
                        let less = if g.kind == Kind::Edge { 0.3 } else if odd { 0.1 } else { 0.0 };
                        let score = f[i] + 0.35 * art.max(edges) - less - 0.4 * lean.abs();
                        if score > best.map_or(0.0, |b| b.0) { best = Some((score, across, Line { at: lo + i as f64 - lean * c, lean })) }
                    }
                }
            }
        }
        best.map(|b| (b.1, b.2))
    }

    fn split(&mut self, region: Region, depth: u32) {
        let r = self.trim(region);
        let Some((across, line)) = (if depth < 14 { self.best_cut(&r) } else { None }) else { return self.add(&r) };
        let (mut first, mut second) = (r, r);
        if across { first.bottom = line; second.top = line } else { first.right = line; second.left = line }
        self.split(first, depth + 1);
        self.split(second, depth + 1);
    }

    fn add(&mut self, r: &Region) {
        let (w, h) = (self.w as f64, self.h as f64);
        let (mut x0, mut x1, mut y0, mut y1) = (1f64, 0f64, 1f64, 0f64);
        for e in [r.top, r.bottom] {
            for s in [r.left, r.right] {
                let y = (e.at + e.lean * s.at) / (1.0 - e.lean * s.lean);
                let (px, py) = (s.value(y).clamp(0.0, w) / w, y.clamp(0.0, h) / h);
                (x0, x1, y0, y1) = (x0.min(px), x1.max(px), y0.min(py), y1.max(py));
            }
        }
        let p = Panel { x: x0, y: y0, w: x1 - x0, h: y1 - y0 };
        if p.w > 0.05 && p.h > 0.04 && p.w * p.h > 0.01 { self.panels.push(p) }
    }
}

/// How abruptly art begins on both sides of a black line. 0 when it does not on either.
fn straight_edges(f: &[f64], i: usize) -> f64 {
    let (mut a, mut b) = (i, i); // the sides of the black band this line is in
    while a > 0 && f[a - 1] >= f[i] - 0.04 { a -= 1 }
    while b < f.len() - 1 && f[b + 1] >= f[i] - 0.04 { b += 1 }
    let (mut before, mut after) = (1f64, 1f64);
    for d in 1..=3 { before = before.min(f[a.saturating_sub(d)]); after = after.min(f[(b + d).min(f.len() - 1)]) }
    let (above, below) = (f[a] - before, f[b] - after);
    if above >= 0.1 && below >= 0.1 && above + below >= 0.8 { (above + below) / 2.0 } else { 0.0 }
}

/// The way a page is read: split it into rows, each row into columns (from the right for manga), each column into rows
/// again, and so on.
pub fn in_order(p: Vec<Panel>, right_to_left: bool) -> Vec<Panel> {
    if p.len() < 2 { return p }
    let rows = groups(&p, |r| (r.y, r.bottom()));
    if rows.len() > 1 { return rows.into_iter().flat_map(|g| in_order(g, right_to_left)).collect() }
    let mut columns = groups(&p, |r| (r.x, r.right()));
    if right_to_left { columns.reverse() }
    if columns.len() > 1 { return columns.into_iter().flat_map(|g| in_order(g, right_to_left)).collect() }
    // Interlocked: start with the panel nearest the corner where reading begins.
    let far = |r: &Panel| r.y + 0.5 * if right_to_left { 1.0 - r.right() } else { r.x };
    let first = (0..p.len()).min_by(|a, b| far(&p[*a]).total_cmp(&far(&p[*b]))).unwrap_or(0);
    let mut rest = p;
    let mut out = vec![rest.remove(first)];
    out.extend(in_order(rest, right_to_left));
    out
}

/// Groups that follow one another along an axis. Slanted panels may overlap a little.
fn groups(p: &[Panel], span: impl Fn(&Panel) -> (f64, f64)) -> Vec<Vec<Panel>> {
    let mut s = p.to_vec();
    s.sort_by(|a, b| { let (a, b) = (span(a), span(b)); (a.0 + a.1).total_cmp(&(b.0 + b.1)) });
    let mut out = vec![vec![s[0]]];
    for k in 1..s.len() {
        // A cut is fine here if everything before it ends about where everything after begins.
        let clear = s[..k].iter().all(|a| s[k..].iter().all(|b| {
            let (a, b) = (span(a), span(b));
            a.1 - b.0 <= 0.25 * (a.1 - a.0).min(b.1 - b.0)
        }));
        if clear { out.push(vec![s[k]]) } else { out.last_mut().expect("starts with one").push(s[k]) }
    }
    out
}
