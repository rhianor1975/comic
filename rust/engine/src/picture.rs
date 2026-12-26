//! Pictures in memory: opening, shrinking, saving as JPEG.
use crate::{Result, guarded};
use fast_image_resize as fir;
use image::{DynamicImage, ImageDecoder, ImageReader};
use std::io::Cursor;

/// Three bytes a pixel, red green blue, no gaps.
#[derive(Clone)]
pub struct Picture { pub w: usize, pub h: usize, pub rgb: Vec<u8> }

impl Picture {
    pub fn open(bytes: &[u8]) -> Result<Picture> {
        guarded(|| {
            let mut r = ImageReader::new(Cursor::new(bytes)).with_guessed_format().map_err(|e| e.to_string())?;
            let mut limits = image::Limits::default();
            limits.max_alloc = Some(700 << 20);
            r.limits(limits);
            let mut d = r.into_decoder().map_err(|e| e.to_string())?;
            let turned = d.orientation().unwrap_or(image::metadata::Orientation::NoTransforms);
            let mut i = DynamicImage::from_decoder(d).map_err(|e| e.to_string())?;
            i.apply_orientation(turned);
            Ok(Picture::on_white(i))
        })
    }

    fn on_white(i: DynamicImage) -> Picture {
        let (w, h) = (i.width() as usize, i.height() as usize);
        if !i.color().has_alpha() { return Picture { w, h, rgb: i.into_rgb8().into_raw() } }
        let mut rgb = Vec::with_capacity(w * h * 3);
        for p in i.into_rgba8().pixels() {
            let a = p[3] as u32;
            for c in 0..3 { rgb.push(((p[c] as u32 * a + 255 * (255 - a) + 127) / 255) as u8) }
        }
        Picture { w, h, rgb }
    }

    pub fn resized(&self, w: usize, h: usize) -> Picture {
        if (w, h) == (self.w, self.h) || w == 0 || h == 0 { return self.clone() }
        let from = fir::images::ImageRef::new(self.w as u32, self.h as u32, &self.rgb, fir::PixelType::U8x3).expect("size matches");
        let mut to = fir::images::Image::new(w as u32, h as u32, fir::PixelType::U8x3);
        let how = fir::ResizeOptions::new().resize_alg(fir::ResizeAlg::Convolution(fir::FilterType::CatmullRom));
        fir::Resizer::new().resize(&from, &mut to, &how).expect("same pixel type");
        Picture { w, h, rgb: to.into_vec() }
    }

    /// No longer than this on its longest side. A webtoon strip goes by its width, or it would shrink to a blurred ribbon.
    pub fn at_most(self, longest: usize) -> Picture {
        let (w, h) = (self.w, self.h);
        let mut m = longest;
        if h > w * 3 && w > 0 { m = h.min(m.max((m * h / w * 2 / 3).min(16000))) }
        let big = w.max(h);
        if big <= m { return self }
        self.resized((w * m / big).max(1), (h * m / big).max(1))
    }

    pub fn jpeg(&self, quality: u8) -> Result<Vec<u8>> {
        if self.w > 65535 || self.h > 65535 { return Err("This page is too large".into()) }
        let mut out = Vec::new();
        let mut e = jpeg_encoder::Encoder::new(&mut out, quality);
        if quality >= 90 { e.set_sampling_factor(jpeg_encoder::SamplingFactor::F_1_1) }
        e.encode(&self.rgb, self.w as u16, self.h as u16, jpeg_encoder::ColorType::Rgb).map_err(|e| e.to_string())?;
        Ok(out)
    }
}
