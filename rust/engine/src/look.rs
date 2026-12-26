//! How a page is cleaned up for the screen: 1 Clean, 2 Vivid, 3 Smooth. The comic's file is never changed.
use crate::picture::Picture;

pub fn apply(p: Picture, look: u8) -> Picture {
    if !(1..=3).contains(&look) || p.w < 3 || p.h < 3 { return p }
    let scale = p.w as f32 / 1230.0;
    let (black, white) = levels(&p);
    let mut p = p;
    if look == 3 {
        for _ in 0..if scale > 1.5 { 2 } else { 1 } { p = median(&p) }
        p = less_noise(&p);
        p.rgb = blur(&p, 0.6 * scale.max(0.7));
    }
    let gain: Vec<f32> = (0..3).map(|c| 1.0 / (white[c] - black[c])).collect();
    let tables: Vec<Vec<f32>> = (0..3).map(|c| (0..256).map(|v| ((v as f32 / 255.0 - black[c]) * gain[c]).clamp(0.0, 1.0) * 255.0).collect()).collect();
    for px in p.rgb.chunks_exact_mut(3) {
        let mut v = [tables[0][px[0] as usize], tables[1][px[1] as usize], tables[2][px[2] as usize]];
        if look != 1 {
            let grey = 0.2125 * v[0] + 0.7154 * v[1] + 0.0721 * v[2];
            for x in &mut v { *x = grey + (*x - grey) * 1.2 }
        }
        for c in 0..3 { px[c] = (v[c] + 0.5) as u8 }
    }
    let (radius, strength) = if look == 3 { (2.0 * scale.max(0.7), 0.9) } else { (1.5, 0.35) };
    let soft = blur(&p, radius);
    for (v, s) in p.rgb.iter_mut().zip(soft) { *v = (*v as f32 + strength * (*v as f32 - s as f32) + 0.5) as u8 }
    p
}

/// What this page has for ink black and paper white, per channel. Pages with no paper to go by
/// keep their white, so a night scene is not blown out and a golden sunset is not bleached.
fn levels(p: &Picture) -> ([f32; 3], [f32; 3]) {
    let (w, h) = (300, (300 * p.h / p.w).max(1));
    let (mut black, mut white) = ([0f32; 3], [1f32; 3]);
    for c in 0..3 {
        let mut counts = [0usize; 256];
        // Single pixels: averaging would lose the ink.
        for y in 0..h { for x in 0..w { counts[p.rgb[((y * p.h / h) * p.w + x * p.w / w) * 3 + c] as usize] += 1 } }
        let value = |share: f32| {
            let mut sum = 0;
            counts.iter().position(|n| { sum += n; sum as f32 >= share * (w * h) as f32 }).unwrap_or(255) as f32 / 255.0
        };
        black[c] = value(0.02).min(0.3);
        white[c] = value(0.95);
    }
    let most = white.iter().fold(0f32, |a, b| a.max(*b));
    let least = white.iter().fold(1f32, |a, b| a.min(*b));
    // Old paper is a pale yellow or grey: red strongest, blue weakest, none far behind.
    let paper = most > 0.7 && least > most * 0.68 && white[0] >= white[1] - 0.03 && white[1] >= white[2] - 0.03;
    if !paper { white = [if most > 0.7 { most } else { 1.0 }; 3] }
    (black, white)
}

/// Each value becomes the middle one of the nine around it: printing dots go, edges stay.
fn median(p: &Picture) -> Picture {
    let mut out = p.rgb.clone();
    let row = p.w * 3;
    for y in 1..p.h - 1 {
        for i in y * row + 3..(y + 1) * row - 3 {
            let mut v = [0u8; 9];
            for (k, r) in [i - row, i, i + row].into_iter().enumerate() { v[k * 3] = p.rgb[r - 3]; v[k * 3 + 1] = p.rgb[r]; v[k * 3 + 2] = p.rgb[r + 3] }
            out[i] = *v.select_nth_unstable(4).1;
        }
    }
    Picture { w: p.w, h: p.h, rgb: out }
}

/// Small differences from the surroundings are noise and go; larger ones are drawing and are sharpened a little.
fn less_noise(p: &Picture) -> Picture {
    let soft = blur(p, 1.0);
    let rgb = p.rgb.iter().zip(soft).map(|(v, s)| {
        let d = *v as f32 - s as f32;
        if d.abs() < 0.06 * 255.0 { s } else { (*v as f32 + 0.3 * d + 0.5) as u8 }
    }).collect();
    Picture { w: p.w, h: p.h, rgb }
}

/// Gaussian blur, across and then down.
fn blur(p: &Picture, sigma: f32) -> Vec<u8> {
    let r = (sigma * 3.0).ceil() as usize;
    let k: Vec<f32> = (0..=2 * r).map(|i| { let d = i as f32 - r as f32; (-d * d / (2.0 * sigma * sigma)).exp() }).collect();
    let sum: f32 = k.iter().sum();
    let k: Vec<u32> = k.iter().map(|v| (v / sum * 65536.0) as u32).collect();
    let fix = 65536 - k.iter().sum::<u32>(); // so that flat colour stays exactly as it is
    let pass = |src: &[u8], w: usize, h: usize, across: bool| {
        let mut out = vec![0u8; src.len()];
        let mut acc = vec![0u32; w * 3];
        for y in 0..h {
            let line = &src[y * w * 3..(y + 1) * w * 3];
            for (a, v) in acc.iter_mut().zip(line) { *a = 32768 + fix * *v as u32 }
            for (j, f) in k.iter().enumerate() {
                if across {
                    for x in 0..w {
                        let s = (x + j).saturating_sub(r).min(w - 1) * 3;
                        for c in 0..3 { acc[x * 3 + c] += f * line[s + c] as u32 }
                    }
                } else {
                    let s = (y + j).saturating_sub(r).min(h - 1) * w * 3;
                    for (a, v) in acc.iter_mut().zip(&src[s..s + w * 3]) { *a += f * *v as u32 }
                }
            }
            for (o, a) in out[y * w * 3..].iter_mut().zip(&acc) { *o = (a >> 16) as u8 }
        }
        out
    };
    let once = pass(&p.rgb, p.w, p.h, true);
    pass(&once, p.w, p.h, false)
}
