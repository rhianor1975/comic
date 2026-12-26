//! Names of files and pages: their order, and what counts as a page or a comic.
use std::cmp::Ordering;
use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

pub const COMICS: [&str; 7] = ["cbz", "zip", "cbr", "rar", "cb7", "7z", "pdf"];
const PICTURES: [&str; 8] = ["jpg", "jpeg", "png", "gif", "bmp", "webp", "tif", "tiff"];

pub fn base(p: &str) -> &str { p.rsplit('/').next().unwrap_or(p) }
pub fn parent(p: &str) -> &str { p.rfind('/').map_or("", |i| &p[..i]) }
pub fn join(folder: &str, name: &str) -> String { if folder.is_empty() { name.into() } else { format!("{folder}/{name}") } }
pub fn is_inside(p: &str, folder: &str) -> bool {
    folder.is_empty() || (p.len() > folder.len() && p.starts_with(folder) && p.as_bytes()[folder.len()] == b'/')
}
pub fn extension(p: &str) -> String { base(p).rfind('.').filter(|i| *i > 0).map_or(String::new(), |i| base(p)[i + 1..].to_lowercase()) }
pub fn stem(p: &str) -> &str { let b = base(p); b.rfind('.').filter(|i| *i > 0).map_or(b, |i| &b[..i]) }

fn hidden(p: &str) -> bool { base(p).starts_with('.') || p.split('/').any(|x| x == "__MACOSX") }
pub fn is_page(p: &str) -> bool { !hidden(p) && PICTURES.contains(&extension(p).as_str()) }
pub fn is_comic(p: &str) -> bool { !hidden(p) && COMICS.contains(&extension(p).as_str()) }

/// Without capitals or accents, for searching.
pub fn fold(s: &str) -> String { s.nfd().filter(|c| !is_combining_mark(*c)).flat_map(char::to_lowercase).collect() }

/// Numbers by value, everything else by letter.
fn by_number(a: &str, b: &str) -> Ordering {
    let (a, b) = (a.as_bytes(), b.as_bytes());
    let (mut i, mut j) = (0, 0);
    while i < a.len() && j < b.len() {
        if a[i].is_ascii_digit() && b[j].is_ascii_digit() {
            let end = |s: &[u8], from: usize| s[from..].iter().position(|c| !c.is_ascii_digit()).map_or(s.len(), |n| from + n);
            let (ni, nj) = (end(a, i), end(b, j));
            let bare = |s: &[u8]| s.iter().position(|c| *c != b'0').unwrap_or(s.len());
            let (x, y) = (&a[i..ni], &b[j..nj]);
            let (vx, vy) = (&x[bare(x)..], &y[bare(y)..]);
            let o = vx.len().cmp(&vy.len()).then_with(|| vx.cmp(vy)).then_with(|| x.len().cmp(&y.len()));
            if o != Ordering::Equal { return o }
            (i, j) = (ni, nj);
        } else {
            // Marks before digits before letters, as Finder and Explorer have it.
            let rank = |c: u8| (c.is_ascii_alphabetic() || c >= 0x80) as u8 * 2 + c.is_ascii_digit() as u8;
            let o = rank(a[i]).cmp(&rank(b[j])).then(a[i].cmp(&b[j]));
            if o != Ordering::Equal { return o }
            i += 1;
            j += 1;
        }
    }
    (a.len() - i).cmp(&(b.len() - j))
}

/// The order of pages in a comic.
pub fn page_order(a: &str, b: &str) -> Ordering { by_number(&a.to_lowercase(), &b.to_lowercase()).then_with(|| a.cmp(b)) }

/// Sorts paths by the name at their end, the way a file window does.
pub fn sort_like_files(list: &mut [String]) { list.sort_by_cached_key(|p| FileKey(fold(base(p)), p.clone())) }

#[derive(PartialEq, Eq)]
struct FileKey(String, String);
impl Ord for FileKey {
    fn cmp(&self, o: &Self) -> Ordering { by_number(&self.0, &o.0).then_with(|| self.1.cmp(&o.1)) }
}
impl PartialOrd for FileKey {
    fn partial_cmp(&self, o: &Self) -> Option<Ordering> { Some(self.cmp(o)) }
}
