//! What the Comic app does behind its screen: one comic open at a time, and the place reached in each one.
use crate::{Result, book::Book, library, lock, names, panels};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Clone, Default, Serialize, Deserialize)]
struct Place { path: String, page: usize, pages: usize, finished: bool, at: u64 }

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Memory { places: HashMap<String, Place>, prefs: HashMap<String, String> }

/// Comics remembered before the oldest are forgotten.
const REMEMBERED: usize = 5000;

pub enum Answer { Json(Value), Bytes(&'static str, Vec<u8>) }

struct Open { id: u64, key: String, path: PathBuf, book: Arc<Book> }
pub struct Reader { file: PathBuf, first: Mutex<Option<PathBuf>>, open: Mutex<Option<Open>>, writing: Mutex<u64> }

impl Reader {
    /// `data`: where to remember things. `first`: the comic the app was started with, if any.
    pub fn new(data: &Path, first: Option<PathBuf>) -> Reader {
        let _ = std::fs::create_dir_all(data);
        Reader { file: data.join("comic.json"), first: Mutex::new(first), open: Mutex::new(None), writing: Mutex::new(0) }
    }

    /// Everything the screen can ask for.
    pub fn call(&self, what: &str, a: &Value) -> Result<Answer> {
        let number = |k: &str| a[k].as_u64().unwrap_or(0) as usize;
        let words = |k: &str| a[k].as_str().unwrap_or("");
        Ok(Answer::Json(match what {
            "start" => json!({"prefs": self.memory().prefs, "open": lock(&self.first).take().map(|p| p.to_string_lossy().into_owned())}),
            "recent" => self.recent(),
            "open" => self.open(Path::new(words("path")))?,
            "beside" => beside(Path::new(words("path"))),
            "page" => { let (kind, d) = self.book(a)?.for_screen(number("n"), number("look") as u8)?; return Ok(Answer::Bytes(kind, d)) }
            "panels" => {
                let p = self.book(a)?.picture(number("n"), 1800)?;
                json!(panels::find(&p, a["rtl"] == true).iter().map(|p| [p.x, p.y, p.w, p.h]).collect::<Vec<_>>())
            }
            "progress" => { self.progress(a, number("page")); Value::Null }
            "pref" => { let (k, v) = (words("key").to_string(), words("value").to_string()); self.remember(|m| { m.prefs.insert(k, v); }); Value::Null }
            _ => return Err(format!("Unknown request: {what}")),
        }))
    }

    fn memory(&self) -> Memory { library::load(&self.file).unwrap_or_default() }
    /// Read again before each change: a second window is a second program, with changes of its own.
    fn remember(&self, change: impl FnOnce(&mut Memory)) {
        let _one = lock(&self.writing);
        let mut m = self.memory();
        change(&mut m);
        if m.places.len() > REMEMBERED {
            let mut ages: Vec<u64> = m.places.values().map(|p| p.at).collect();
            ages.sort_unstable();
            let oldest = ages[ages.len() - REMEMBERED];
            m.places.retain(|_, p| p.at >= oldest);
        }
        // Reading goes on even where nothing can be saved.
        if let Err(e) = library::save(&m, &self.file, true) { eprintln!("Could not save the place: {e}") }
    }

    fn recent(&self) -> Value {
        let mut all: Vec<Place> = self.memory().places.into_values().collect();
        all.sort_by_key(|p| std::cmp::Reverse(p.at));
        json!(all.iter().take(30).filter(|p| Path::new(&p.path).exists()).take(6)
            .map(|p| json!({"name": title(Path::new(&p.path)), "path": p.path, "page": p.page, "pages": p.pages, "finished": p.finished})).collect::<Vec<_>>())
    }

    fn open(&self, path: &Path) -> Result<Value> {
        if !path.exists() { return Err("It is no longer there".into()) }
        let book = Arc::new(Book::open(path)?);
        // By what is in the file, so that a comic moved or renamed keeps its place.
        let key = library::fingerprint(path).unwrap_or_else(|| path.to_string_lossy().into());
        let place = self.memory().places.remove(&key).unwrap_or_default();
        let pages = book.len();
        let page = if place.finished { 0 } else { place.page.min(pages - 1) };
        let mut o = lock(&self.open);
        let id = o.as_ref().map_or(1, |b| b.id + 1);
        *o = Some(Open { id, key, path: path.into(), book });
        Ok(json!({"id": id, "path": path.to_string_lossy(), "name": title(path), "pages": pages, "page": page,
                  "folder": path.parent().map(|p| p.to_string_lossy())}))
    }

    fn book(&self, a: &Value) -> Result<Arc<Book>> {
        lock(&self.open).as_ref().filter(|b| a["id"] == b.id).map(|b| b.book.clone()).ok_or_else(|| "That comic was closed".into())
    }

    fn progress(&self, a: &Value, page: usize) {
        let Some((key, path, pages)) = lock(&self.open).as_ref().filter(|b| a["id"] == b.id).map(|b| (b.key.clone(), b.path.to_string_lossy().into_owned(), b.book.len())) else { return };
        let at = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64);
        self.remember(|m| {
            // Only looking at a comic already read does not make it unread; turning a page does.
            let kept = m.places.get(&key).filter(|p| p.finished && page == 0).map(|p| p.page);
            m.places.insert(key, Place { path, page: kept.unwrap_or(page), pages, finished: kept.is_some() || page + 1 >= pages, at });
        });
    }
}

fn title(p: &Path) -> String {
    let n = library::folder_name(p);
    if p.is_dir() { n } else { names::stem(&n).into() }
}

/// The comics before and after this one in its folder; for a folder of pictures, the folders beside it.
fn beside(path: &Path) -> Value {
    let (Some(folder), dirs) = (path.parent(), path.is_dir()) else { return json!({}) };
    let mut all: Vec<String> = std::fs::read_dir(folder).into_iter().flatten().flatten()
        .filter(|e| e.path().is_dir() == dirs).map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| if dirs { !n.starts_with('.') } else { names::is_comic(n) }).collect();
    names::sort_like_files(&mut all);
    let Some(i) = path.file_name().and_then(|n| all.iter().position(|x| *x == n.to_string_lossy())) else { return json!({}) };
    let one = |n: Option<&String>| n.map(|n| { let p = folder.join(n); json!({"name": title(&p), "path": p.to_string_lossy()}) });
    json!({"prev": one(i.checked_sub(1).and_then(|i| all.get(i))), "next": one(all.get(i + 1))})
}
