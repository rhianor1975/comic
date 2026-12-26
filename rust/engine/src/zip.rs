//! A forgiving ZIP reader. Many old .cbz files have a wrong number somewhere, or lost their end.
use crate::{Result, lock};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;
use std::sync::Mutex;

struct Entry { method: u16, packed: u64, at: u64 }
pub struct Zip { pub names: Vec<String>, entries: Vec<Entry>, file: Mutex<File> }

fn n16(b: &[u8], i: usize) -> u64 { b.get(i..i + 2).map_or(0, |b| u16::from_le_bytes([b[0], b[1]]) as u64) }
fn n32(b: &[u8], i: usize) -> u64 { n16(b, i) | n16(b, i + 2) << 16 }
fn n64(b: &[u8], i: usize) -> u64 { n32(b, i) | n32(b, i + 4) << 32 }

fn read_at(f: &mut File, at: u64, most: u64) -> Result<Vec<u8>> {
    let mut b = Vec::new();
    f.seek(SeekFrom::Start(at)).and_then(|_| f.take(most).read_to_end(&mut b)).map_err(|e| e.to_string())?;
    Ok(b)
}

/// Only ever shown or sorted, never used to find the page again.
fn name(b: &[u8]) -> String { String::from_utf8_lossy(b).replace('\\', "/") }

impl Zip {
    pub fn open(path: &Path) -> Result<Zip> {
        let mut f = File::open(path).map_err(|e| e.to_string())?;
        let size = f.metadata().map_err(|e| e.to_string())?.len();
        let found = match from_list(&mut f, size)? { v if v.is_empty() => from_headers(&mut f, size)?, v => v };
        if found.is_empty() { return Err("This is not a comic, or it is damaged".into()) }
        let (names, entries) = found.into_iter().unzip();
        Ok(Zip { names, entries, file: Mutex::new(f) })
    }

    pub fn read(&self, i: usize) -> Result<Vec<u8>> {
        let e = &self.entries[i];
        let raw = {
            let mut f = lock(&self.file);
            let head = read_at(&mut f, e.at, 30)?;
            if !head.starts_with(b"PK\x03\x04") { return Err("This page is damaged".into()) }
            read_at(&mut f, e.at + 30 + n16(&head, 26) + n16(&head, 28), e.packed)?
        };
        match e.method {
            0 => Ok(raw),
            8 => {
                let mut out = Vec::new();
                // Most of a page is better than none of it.
                match flate2::read::DeflateDecoder::new(&raw[..]).take(1 << 30).read_to_end(&mut out) {
                    Err(_) if out.is_empty() => Err("This page is damaged".into()),
                    _ => Ok(out),
                }
            }
            m => Err(format!("This page is packed in a way I can't read ({m})")),
        }
    }
}

/// From the list at the end of the file.
fn from_list(f: &mut File, size: u64) -> Result<Vec<(String, Entry)>> {
    let from = size.saturating_sub(65_557 + 20);
    let tail = read_at(f, from, 65_577)?;
    let Some(end) = tail.windows(4).rposition(|w| w == b"PK\x05\x06") else { return Ok(vec![]) };
    let (mut length, mut at) = (n32(&tail, end + 12), n32(&tail, end + 16));
    let mut list_end = from + end as u64;
    if at == 0xFFFF_FFFF || length == 0xFFFF_FFFF || n16(&tail, end + 10) == 0xFFFF {
        if let Some(l) = end.checked_sub(20).filter(|l| tail[*l..].starts_with(b"PK\x06\x07")) {
            let big = read_at(f, n64(&tail, l + 8), 56)?;
            if big.starts_with(b"PK\x06\x06") { (length, at, list_end) = (n64(&big, 40), n64(&big, 48), n64(&tail, l + 8)) }
        }
    }
    // Read up to where the end begins, whatever length is claimed.
    let mut list = read_at(f, at, list_end.saturating_sub(at).min(200 << 20))?;
    let mut shift = 0;
    if !list.starts_with(b"PK\x01\x02") {
        // Something was put in front of the archive.
        let real = list_end.saturating_sub(length);
        list = read_at(f, real, length.min(200 << 20))?;
        shift = real.wrapping_sub(at);
    }
    let (mut out, mut i) = (vec![], 0);
    while list.get(i..i + 4) == Some(b"PK\x01\x02") && list.len() >= i + 46 {
        let (nl, xl, cl) = (n16(&list, i + 28) as usize, n16(&list, i + 30) as usize, n16(&list, i + 32) as usize);
        let (mut packed, full, mut at) = (n32(&list, i + 20), n32(&list, i + 24), n32(&list, i + 42));
        let extra = list.get(i + 46 + nl..(i + 46 + nl + xl).min(list.len())).unwrap_or(&[]);
        let mut x = 0;
        while x + 4 <= extra.len() {
            if n16(extra, x) == 1 {
                let mut p = x + 4 + if full == 0xFFFF_FFFF { 8 } else { 0 };
                if packed == 0xFFFF_FFFF { packed = n64(extra, p); p += 8 }
                if at == 0xFFFF_FFFF { at = n64(extra, p) }
            }
            x += 4 + n16(extra, x + 2) as usize;
        }
        let bytes = &list[(i + 46).min(list.len())..(i + 46 + nl).min(list.len())];
        out.push((name(bytes), Entry { method: n16(&list, i + 10) as u16, packed, at: at.wrapping_add(shift) }));
        i += 46 + nl + xl + cl;
    }
    // If the first page is not where the list says, the list is no use.
    if let Some((_, e)) = out.iter().find(|(n, _)| !n.ends_with('/')) {
        if !read_at(f, e.at, 4)?.starts_with(b"PK\x03\x04") { return Ok(vec![]) }
    }
    Ok(out)
}

/// Without the list, for files cut short: from what stands in front of each page.
fn from_headers(f: &mut File, size: u64) -> Result<Vec<(String, Entry)>> {
    if size > 1 << 30 { return Ok(vec![]) }
    let d = read_at(f, 0, size)?;
    let (mut out, mut i) = (vec![], 0);
    while let Some(n) = d[i.min(d.len())..].windows(4).position(|w| w == b"PK\x03\x04") {
        i += n;
        let data = i + 30 + (n16(&d, i + 26) + n16(&d, i + 28)) as usize;
        if data > d.len() { break }
        let mut packed = n32(&d, i + 18) as usize;
        if packed == 0 && n16(&d, i + 6) & 8 != 0 {
            // The length comes after the page. The unpacking stops by itself, so the next page's start will do.
            packed = d[data..].windows(4).position(|w| w == b"PK\x03\x04" || w == b"PK\x01\x02").unwrap_or(d.len() - data);
        }
        let named = name(&d[i + 30..i + 30 + n16(&d, i + 26) as usize]);
        out.push((named, Entry { method: n16(&d, i + 8) as u16, packed: packed.min(d.len() - data) as u64, at: i as u64 }));
        i = data.saturating_add(packed);
    }
    Ok(out)
}
