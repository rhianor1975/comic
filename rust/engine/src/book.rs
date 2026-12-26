//! One comic: its pages, whatever kind of file they are packed in.
use crate::{Result, guarded, lock, look, names, picture::Picture, zip::Zip};
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

pub enum Page { File(Vec<u8>), Drawn(Picture) }

trait Pages: Send + Sync {
    fn names(&self) -> Vec<String>;
    fn page(&self, i: usize) -> Result<Page>;
}

pub struct Book { pages: Box<dyn Pages>, names: Vec<String> }

const EMPTY: &str = "No pages found";
fn text(e: impl std::fmt::Display) -> String { e.to_string() }

impl Book {
    pub fn open(path: &Path) -> Result<Book> { Book::at_depth(path, 0) }

    fn at_depth(path: &Path, depth: u32) -> Result<Book> {
        let pages = guarded(|| open_pages(path, depth))?;
        let names = pages.names();
        if names.is_empty() { return Err(EMPTY.into()) }
        Ok(Book { pages, names })
    }

    pub fn len(&self) -> usize { self.names.len() }
    pub fn is_empty(&self) -> bool { self.names.is_empty() }
    pub fn name(&self, i: usize) -> &str { &self.names[i] }
    pub fn page(&self, i: usize) -> Result<Page> {
        if i >= self.len() { return Err("No such page".into()) }
        guarded(|| self.pages.page(i))
    }
    pub fn picture(&self, i: usize, longest: usize) -> Result<Picture> {
        Ok(match self.page(i)? { Page::File(d) => Picture::open(&d)?, Page::Drawn(p) => p }.at_most(longest))
    }
    /// A page as a picture file a web view can show, cleaned up if a look was chosen.
    pub fn for_screen(&self, i: usize, look: u8) -> Result<(&'static str, Vec<u8>)> {
        let jpeg = |p: Picture, q| Ok(("image/jpeg", p.jpeg(q)?));
        if look > 0 { return jpeg(look::apply(self.picture(i, 4000)?, look), 92) }
        match self.page(i)? {
            // Web views show these as they are; anything else becomes a JPEG.
            Page::File(d) => match kind(&d) {
                Some(k) => Ok((k, d)),
                None => jpeg(Picture::open(&d).map_err(|_| format!("Page {} is damaged", i + 1))?.at_most(4000), 90),
            },
            Page::Drawn(p) => jpeg(p, 90),
        }
    }
}

fn kind(d: &[u8]) -> Option<&'static str> {
    if d.starts_with(&[0xFF, 0xD8, 0xFF]) { return Some("image/jpeg") }
    if d.starts_with(b"\x89PNG") { return Some("image/png") }
    if d.starts_with(b"GIF8") { return Some("image/gif") }
    (d.len() > 12 && d.starts_with(b"RIFF") && &d[8..12] == b"WEBP").then_some("image/webp")
}

fn open_pages(path: &Path, depth: u32) -> Result<Box<dyn Pages>> {
    if path.is_dir() { return Ok(Box::new(Folder::open(path)?)) }
    // By what is in it: plenty of .cbz files are really RARs, and the other way round.
    let mut head = Vec::new();
    File::open(path).map_err(text)?.take(1024).read_to_end(&mut head).map_err(text)?;
    if head.windows(5).any(|w| w == b"%PDF-") { return Ok(Box::new(Pdf::open(path)?)) }
    // A RAR that unpacks itself, given a comic's name: the program comes first.
    if head.starts_with(b"MZ") { File::open(path).map_err(text)?.take(2 << 20).read_to_end({ head.clear(); &mut head }).map_err(text)?; }
    let archive: Box<dyn Archive> = if head.starts_with(b"7z\xBC\xAF\x27\x1C") {
        Box::new(Seven::open(path)?)
    } else if head.windows(6).any(|w| w == b"Rar!\x1a\x07") {
        Box::new(Rar::open(path)?)
    } else {
        Box::new(Zip::open(path)?)
    };
    let mut order: Vec<usize> = (0..archive.names().len()).filter(|i| names::is_page(&archive.names()[*i])).collect();
    if order.is_empty() {
        if depth < 3 { return Ok(Box::new(Packed::open(archive.as_ref(), depth)?)) }
        return Err(EMPTY.into());
    }
    order.sort_by(|a, b| names::page_order(&archive.names()[*a], &archive.names()[*b]));
    Ok(Box::new(Loose { archive, order }))
}

// Archives

/// Entries go by position: names can repeat, or be in an encoding nobody remembers.
trait Archive: Send + Sync {
    fn names(&self) -> &[String];
    fn read(&self, i: usize) -> Result<Vec<u8>>;
    fn unpack(&self, i: usize, to: &Path) -> Result<()> { fs::write(to, self.read(i)?).map_err(text) }
}

struct Loose { archive: Box<dyn Archive>, order: Vec<usize> }
impl Pages for Loose {
    fn names(&self) -> Vec<String> { self.order.iter().map(|i| self.archive.names()[*i].clone()).collect() }
    fn page(&self, i: usize) -> Result<Page> {
        let d = self.archive.read(self.order[i])?;
        if d.is_empty() { Err("This page is empty".into()) } else { Ok(Page::File(d)) }
    }
}

impl Archive for Zip {
    fn names(&self) -> &[String] { &self.names }
    fn read(&self, i: usize) -> Result<Vec<u8>> { Zip::read(self, i) }
}

struct Rar { path: PathBuf, names: Vec<String> }
impl Rar {
    fn open(path: &Path) -> Result<Rar> {
        let mut names = Vec::new();
        for e in unrar::Archive::new(path).open_for_listing().map_err(text)? {
            match e {
                Ok(e) => names.push(if e.is_directory() { String::new() } else { e.filename.to_string_lossy().replace('\\', "/") }),
                Err(e) if names.is_empty() => return Err(e.to_string()),
                Err(_) => break, // cut short: read what is there
            }
        }
        Ok(Rar { path: path.into(), names })
    }

    fn at<T>(&self, i: usize, f: impl FnOnce(unrar::OpenArchive<unrar::Process, unrar::CursorBeforeFile>) -> unrar::UnrarResult<T>) -> Result<T> {
        let mut a = unrar::Archive::new(&self.path).open_for_processing().map_err(text)?;
        for _ in 0..i {
            match a.read_header().map_err(text)? {
                Some(e) => a = e.skip().map_err(text)?,
                None => return Err("This archive is cut short".into()),
            }
        }
        match a.read_header().map_err(text)? { Some(e) => f(e).map_err(text), None => Err("This archive is cut short".into()) }
    }
}
impl Archive for Rar {
    fn names(&self) -> &[String] { &self.names }
    fn read(&self, i: usize) -> Result<Vec<u8>> { self.at(i, |e| e.read().map(|r| r.0)) }
    fn unpack(&self, i: usize, to: &Path) -> Result<()> { self.at(i, |e| e.extract_to(to).map(|_| ())) }
}

struct Seven { names: Vec<String>, seven: Mutex<sevenz_rust2::ArchiveReader<File>> }
impl Seven {
    fn open(path: &Path) -> Result<Seven> {
        let r = sevenz_rust2::ArchiveReader::open(path, sevenz_rust2::Password::empty()).map_err(text)?;
        let names = r.archive().files.iter().map(|f| if f.is_directory() { String::new() } else { f.name().to_string() }).collect();
        Ok(Seven { names, seven: Mutex::new(r) })
    }
}
impl Archive for Seven {
    fn names(&self) -> &[String] { &self.names }
    fn read(&self, i: usize) -> Result<Vec<u8>> { lock(&self.seven).read_file(&self.names[i]).map_err(text) }
}

// Comics packed inside another archive

/// A .rar holding a .cbr, or several: read as one comic, its parts in order.
struct Packed { parts: Vec<(String, Book)>, index: Vec<(usize, usize)>, _folder: Scratch }

/// Where parts are unpacked to. Goes away with the comic.
struct Scratch(PathBuf);
impl Drop for Scratch { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

static SCRATCH: OnceLock<PathBuf> = OnceLock::new();
/// Call once, at the start: a folder of our own, emptied of anything a crash left behind.
pub fn set_scratch(folder: PathBuf) {
    let _ = fs::remove_dir_all(&folder);
    let _ = SCRATCH.set(folder);
}
fn new_scratch() -> Result<Scratch> {
    static N: AtomicU64 = AtomicU64::new(0);
    let base = SCRATCH.get_or_init(|| std::env::temp_dir().join(format!("comics-{}", std::process::id())));
    let d = base.join(N.fetch_add(1, Ordering::Relaxed).to_string());
    fs::create_dir_all(&d).map_err(text)?;
    Ok(Scratch(d))
}

impl Packed {
    fn open(outer: &dyn Archive, depth: u32) -> Result<Packed> {
        let mut inside: Vec<usize> = (0..outer.names().len()).filter(|i| names::is_comic(&outer.names()[*i])).collect();
        if inside.is_empty() { return Err(EMPTY.into()) }
        inside.sort_by(|a, b| names::page_order(&outer.names()[*a], &outer.names()[*b]));
        let folder = new_scratch()?;
        let mut parts = Vec::new();
        for (n, i) in inside.into_iter().enumerate() {
            let name = &outer.names()[i];
            let file = folder.0.join(format!("{n}.{}", names::extension(name)));
            // Anything else in there, such as a packed document, is passed over.
            match outer.unpack(i, &file).and_then(|_| Book::at_depth(&file, depth + 1)) {
                Ok(b) => parts.push((names::stem(name).to_string(), b)),
                Err(_) => { let _ = fs::remove_file(&file); }
            }
        }
        let index: Vec<_> = parts.iter().enumerate().flat_map(|(k, p)| (0..p.1.len()).map(move |i| (k, i))).collect();
        if index.is_empty() { return Err(EMPTY.into()) }
        Ok(Packed { parts, index, _folder: folder })
    }
}
impl Pages for Packed {
    fn names(&self) -> Vec<String> { self.index.iter().map(|(k, i)| format!("{}/{}", self.parts[*k].0, self.parts[*k].1.name(*i))).collect() }
    fn page(&self, i: usize) -> Result<Page> { let (k, i) = self.index[i]; self.parts[k].1.page(i) }
}

// Other kinds

struct Folder { files: Vec<PathBuf> }
impl Folder {
    fn open(path: &Path) -> Result<Folder> {
        let mut files: Vec<PathBuf> = fs::read_dir(path).map_err(text)?.flatten().map(|e| e.path())
            .filter(|p| p.is_file() && p.file_name().is_some_and(|n| names::is_page(&n.to_string_lossy()))).collect();
        files.sort_by(|a, b| names::page_order(&a.to_string_lossy(), &b.to_string_lossy()));
        Ok(Folder { files })
    }
}
impl Pages for Folder {
    fn names(&self) -> Vec<String> { self.files.iter().map(|f| f.file_name().unwrap_or_default().to_string_lossy().into()).collect() }
    fn page(&self, i: usize) -> Result<Page> { fs::read(&self.files[i]).map(Page::File).map_err(text) }
}

struct Pdf(hayro::hayro_syntax::Pdf);
struct Mapped(memmap2::Mmap);
impl AsRef<[u8]> for Mapped { fn as_ref(&self) -> &[u8] { &self.0 } }
impl Pdf {
    fn open(path: &Path) -> Result<Pdf> {
        let f = File::open(path).map_err(text)?;
        // Safety: comics are not rewritten in place while they are being read.
        let map = unsafe { memmap2::Mmap::map(&f) }.map_err(text)?;
        let data = std::sync::Arc::new(Mapped(map));
        hayro::hayro_syntax::Pdf::new(data).map(Pdf).map_err(|e| format!("This PDF can't be opened: {e:?}"))
    }
}
impl Pages for Pdf {
    fn names(&self) -> Vec<String> { (1..=self.0.pages().len()).map(|n| format!("Page {n}")).collect() }
    fn page(&self, i: usize) -> Result<Page> {
        use hayro::{PixmapSettings, RenderCache, RenderSettings, hayro_interpret::InterpreterSettings, render, vello_cpu::color::palette::css::WHITE};
        let p = &self.0.pages()[i];
        let (w, h) = p.render_dimensions();
        let s = (2600.0 / w.max(h).max(1.0)).min(8.0);
        let m = render(p, &RenderCache::new(), &InterpreterSettings::default(), &RenderSettings::default(),
                       &PixmapSettings { x_scale: s, y_scale: s, bg_color: WHITE });
        let rgb = m.data_as_u8_slice().chunks_exact(4).flat_map(|p| [p[0], p[1], p[2]]).collect();
        Ok(Page::Drawn(Picture { w: m.width() as usize, h: m.height() as usize, rgb }))
    }
}
