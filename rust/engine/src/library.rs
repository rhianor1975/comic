//! The comics folders exactly as they are on disk. With one folder, its contents are the top level; with several, each is
//! a folder at the top, and the first part of every path is its name. The collection itself is only ever read.
use crate::{Result, book::Book, lock, names};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// What we remember about one file. Thrown away when its size or date changes.
#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Record {
    pub size: i64,
    pub mtime: f64,
    /// Made from the contents, so a moved comic keeps its place and cover.
    #[serde(skip_serializing_if = "Option::is_none")] pub id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")] pub pages: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")] pub unreadable: Option<bool>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Progress {
    pub page: usize,
    pub pages: usize,
    pub finished: bool,
    /// Seconds since 2001, as the Mac app wrote it.
    pub at: f64,
}

#[derive(Clone, Default)]
pub struct Folder {
    pub path: String,
    pub folders: Vec<String>,
    pub comics: Vec<String>,
    /// Comics here and below.
    pub count: usize,
    pub cover: Option<String>,
}

pub struct Root { pub name: String, pub path: PathBuf } // name is "" when it is the only one

#[derive(Default)]
struct State {
    files: HashMap<String, Record>,
    folders: HashMap<String, Arc<Folder>>,
    progress: HashMap<String, Progress>, // by fingerprint
    offline: HashSet<String>,            // folders whose drive went away
    scanning: bool,
    last_scan: Option<Instant>,
    stopped: bool,
    changed: bool,
    waiting: usize, // covers somebody is looking at an empty space for
}

pub struct Library { pub roots: Vec<Root>, data: PathBuf, state: Mutex<State>, slots: (Mutex<usize>, Condvar), saving: Mutex<()> }

pub struct Status { pub total: usize, pub covered: usize, pub unreadable: usize, pub offline: Vec<String>, pub scanning: bool }

pub fn folder_name(p: &Path) -> String { p.file_name().map_or_else(|| p.to_string_lossy().into(), |n| n.to_string_lossy().into()) }

/// Written beside and then swapped in, so a power cut cannot leave half a file.
pub fn save<T: Serialize>(v: &T, to: &Path, private: bool) -> Result<()> {
    let beside = to.with_extension("new");
    let write = || -> std::io::Result<()> {
        let mut o = File::options();
        o.write(true).create(true).truncate(true);
        #[cfg(unix)]
        if private { std::os::unix::fs::OpenOptionsExt::mode(&mut o, 0o600); }
        let mut f = o.open(&beside)?;
        f.write_all(&serde_json::to_vec(v)?)?;
        f.sync_all()?;
        fs::rename(&beside, to)
    };
    let _ = private;
    write().map_err(|e| e.to_string())
}

pub fn load<T: DeserializeOwned>(from: &Path) -> Option<T> {
    let d = fs::read(from).ok()?;
    match serde_json::from_slice(&d) {
        Ok(v) => Some(v),
        Err(_) => {
            // Never overwrite something we could not read: set it aside.
            let _ = fs::rename(from, from.with_extension(format!("damaged-{}", now() as i64)));
            None
        }
    }
}

fn now() -> f64 { SystemTime::now().duration_since(UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64()) }

impl Library {
    pub fn open(folders: &[PathBuf], data: &Path) -> Arc<Library> {
        let mut roots: Vec<Root> = vec![];
        for p in folders {
            let own = folder_name(p);
            let (mut name, mut n) = (own.clone(), 2);
            while roots.iter().any(|r| r.name.to_lowercase() == name.to_lowercase()) { name = format!("{own} ({n})"); n += 1 }
            roots.push(Root { name: if folders.len() == 1 { String::new() } else { name }, path: p.clone() });
        }
        let _ = fs::create_dir_all(data.join("covers"));
        let mut s = State { progress: load(&data.join("progress.json")).unwrap_or_default(), ..Default::default() };
        for r in &roots {
            for (p, rec) in load::<HashMap<String, Record>>(&index_file(data, r)).unwrap_or_default() { s.files.insert(names::join(&r.name, &p), rec); }
        }
        s.folders = build(s.files.keys(), &roots);
        Arc::new(Library { roots, data: data.into(), state: Mutex::new(s), slots: (Mutex::new(3), Condvar::new()), saving: Mutex::new(()) })
    }

    pub fn stop(&self) { lock(&self.state).stopped = true; self.save_index() }
    fn stopped(&self) -> bool { lock(&self.state).stopped }

    fn save_index(&self) {
        let _one = lock(&self.saving);
        let parts: Vec<HashMap<String, Record>> = {
            let mut s = lock(&self.state);
            if !s.changed { return }
            s.changed = false;
            self.roots.iter().map(|r| {
                let skip = if r.name.is_empty() { 0 } else { r.name.len() + 1 };
                s.files.iter().filter(|(p, _)| names::is_inside(p, &r.name)).map(|(p, v)| (p[skip..].to_string(), v.clone())).collect()
            }).collect()
        };
        for (r, own) in self.roots.iter().zip(&parts) {
            if let Err(e) = save(own, &index_file(&self.data, r), false) { eprintln!("could not save the library list: {e}"); lock(&self.state).changed = true }
        }
    }

    // Scanning

    /// Walk the folders again. `retry` also gives unreadable files another chance.
    pub fn scan(&self, retry: bool) {
        let old = {
            let mut s = lock(&self.state);
            if s.scanning || s.stopped { return }
            s.scanning = true;
            s.files.clone()
        };
        let (mut found, mut gone) = (HashMap::new(), HashSet::new());
        for r in &self.roots {
            let (mut mine, mut ok) = (HashMap::new(), true);
            walk(&r.path, &r.name, true, &old, &mut mine, &mut ok, 0);
            let mut known = old.iter().filter(|(p, _)| names::is_inside(p, &r.name)).peekable();
            // A drive that went away looks empty; keep what we knew instead of forgetting it.
            if !ok || (mine.is_empty() && known.peek().is_some()) {
                gone.insert(r.name.clone());
                mine = known.map(|(p, v)| (p.clone(), v.clone())).collect();
            }
            found.extend(mine);
        }
        {
            let mut s = lock(&self.state);
            s.scanning = false;
            s.last_scan = Some(Instant::now());
            let lost = gone.len() == self.roots.len();
            s.offline = gone;
            if s.stopped || lost { return }
            for (p, rec) in &mut found {
                if let Some(k) = s.files.get(p).filter(|k| k.size == rec.size && (k.mtime - rec.mtime).abs() < 0.01) {
                    *rec = k.clone();
                    if retry { rec.unreadable = None }
                }
            }
            s.folders = build(found.keys(), &self.roots);
            s.files = found;
            s.changed = true;
        }
        self.save_index();
    }

    pub fn scan_if_stale(self: &Arc<Self>) {
        let s = lock(&self.state);
        if s.scanning || s.last_scan.is_none_or(|t| t.elapsed() < Duration::from_secs(120)) { return }
        drop(s);
        let me = self.clone();
        std::thread::spawn(move || me.scan(false));
    }

    // Lookup

    /// Only paths found by a scan are ever opened, so a request cannot reach outside the library.
    pub fn file(&self, path: &str) -> Option<PathBuf> {
        if !lock(&self.state).files.contains_key(path) { return None }
        let r = self.root(path)?;
        let rel = if r.name.is_empty() { path } else { &path[r.name.len() + 1..] };
        let mut p = r.path.clone();
        p.extend(rel.split('/'));
        Some(p)
    }
    fn root(&self, path: &str) -> Option<&Root> { self.roots.iter().find(|r| names::is_inside(path, &r.name)) }
    pub fn folder(&self, path: &str) -> Option<Arc<Folder>> { lock(&self.state).folders.get(path).cloned() }
    pub fn all_folders(&self) -> Vec<Arc<Folder>> { lock(&self.state).folders.values().cloned().collect() }
    pub fn record(&self, path: &str) -> Option<Record> { lock(&self.state).files.get(path).cloned() }
    pub fn progress(&self, path: &str) -> Option<Progress> { progress(&lock(&self.state), path).cloned() }

    pub fn status(&self) -> Status {
        let s = lock(&self.state);
        let unreadable = s.files.values().filter(|r| r.unreadable == Some(true)).count();
        let covered = s.files.values().filter(|r| r.unreadable != Some(true) && r.pages.is_some()).count();
        let offline = self.roots.iter().filter(|r| s.offline.contains(&r.name)).map(|r| folder_name(&r.path)).collect();
        Status { total: s.files.len(), covered, unreadable, offline, scanning: s.scanning }
    }

    pub fn next(&self, path: &str) -> Option<String> { next(&lock(&self.state), path) }

    /// The comic to carry on with here: the last one left half-read, or the next after the last finished.
    pub fn carry_on(&self, folder: &str) -> Option<String> {
        let s = lock(&self.state);
        if s.progress.is_empty() { return None }
        let mut recent: Vec<(&String, &Progress)> = s.files.iter().filter(|(p, r)| r.id.is_some() && names::is_inside(p, folder))
            .filter_map(|(p, r)| Some((p, s.progress.get(r.id.as_ref()?)?))).collect();
        recent.sort_by(|a, b| b.1.at.total_cmp(&a.1.at).then_with(|| a.0.cmp(b.0)));
        for (p, g) in recent {
            if !g.finished { if g.page > 0 { return Some(p.clone()) } continue }
            let mut n = next(&s, p);
            while let Some(c) = &n { if progress(&s, c).is_some_and(|g| g.finished) { n = next(&s, c) } else { return n } }
        }
        None
    }

    pub fn search(&self, query: &str, folder: &str) -> (Vec<String>, Vec<String>) {
        let q = names::fold(query);
        let words: Vec<&str> = q.split_whitespace().collect();
        if words.is_empty() { return Default::default() }
        let hit = |p: &&String| !p.is_empty() && names::is_inside(p, folder) && { let n = names::fold(names::base(p)); words.iter().all(|w| n.contains(w)) };
        let (mut f, mut c): (Vec<String>, Vec<String>) = {
            let s = lock(&self.state);
            (s.folders.keys().filter(hit).cloned().collect(), s.files.keys().filter(hit).cloned().collect())
        };
        names::sort_like_files(&mut f);
        names::sort_like_files(&mut c);
        (f, c)
    }

    // Progress

    pub fn set_progress(&self, path: &str, page: usize, pages: usize) {
        let Some(id) = self.identify(path).filter(|_| pages > 0) else { return };
        let page = page.min(pages - 1);
        self.change_progress(|all| {
            let finished = page == pages - 1 || all.get(&id).is_some_and(|g| g.finished);
            all.insert(id, Progress { page, pages, finished, at: now() - 978_307_200.0 });
        })
    }

    pub fn mark(&self, path: &str, read: bool) {
        let Some(id) = self.identify(path) else { return };
        let pages = self.record(path).and_then(|r| r.pages).unwrap_or(1).max(1);
        self.change_progress(|all| {
            if read { all.insert(id, Progress { page: pages - 1, pages, finished: true, at: now() - 978_307_200.0 }); } else { all.remove(&id); }
        })
    }

    fn change_progress(&self, f: impl FnOnce(&mut HashMap<String, Progress>)) {
        let _one = lock(&self.saving);
        let all = { let mut s = lock(&self.state); f(&mut s.progress); s.progress.clone() };
        if let Err(e) = save(&all, &self.data.join("progress.json"), false) { eprintln!("could not save your place: {e}") }
    }

    fn identify(&self, path: &str) -> Option<String> {
        if let Some(id) = self.record(path)?.id { return Some(id) }
        let id = fingerprint(&self.file(path)?)?;
        self.update(path, |r| r.id = Some(id.clone()));
        Some(id)
    }

    fn update(&self, path: &str, f: impl FnOnce(&mut Record)) {
        let mut s = lock(&self.state);
        if let Some(r) = s.files.get_mut(path) { f(r); s.changed = true }
    }

    // Covers

    fn cover_file(&self, id: &str) -> PathBuf { self.data.join("covers").join(&id[..2]).join(format!("{id}.jpg")) }

    /// The cover picture, made from page one if it is not there yet.
    pub fn cover(&self, path: &str) -> Option<PathBuf> { self.cover_at(path, None) }

    fn cover_at(&self, path: &str, worker: Option<usize>) -> Option<PathBuf> {
        let rec = self.record(path).filter(|r| r.unreadable != Some(true))?;
        if let (Some(id), Some(_)) = (&rec.id, rec.pages) {
            let f = self.cover_file(id);
            if f.exists() { return Some(f) }
        }
        if worker.is_none() { lock(&self.state).waiting += 1 }
        let mut free = lock(&self.slots.0);
        while *free == 0 { free = self.slots.1.wait(free).unwrap_or_else(|e| e.into_inner()) }
        *free -= 1;
        drop(free);
        let made = self.make_cover(path, worker);
        *lock(&self.slots.0) += 1;
        self.slots.1.notify_one();
        if worker.is_none() { lock(&self.state).waiting -= 1 }
        made
    }

    fn make_cover(&self, path: &str, worker: Option<usize>) -> Option<PathBuf> {
        let src = self.file(path)?;
        let making = worker.map(|w| self.data.join(format!("making-{w}")));
        if let Some(m) = &making { let _ = fs::write(m, path); }
        let made = (|| {
            let id = self.identify(path).ok_or("it can't be read")?;
            let out = self.cover_file(&id);
            let book = Book::open(&src)?;
            if !out.exists() {
                // A damaged first page should not cost the comic its cover.
                let p = (0..book.len().min(3)).find_map(|i| book.picture(i, 640).ok()).ok_or("no readable page")?;
                fs::create_dir_all(out.parent().expect("has a folder")).map_err(|e| e.to_string())?;
                let beside = out.with_extension(format!("new{}", worker.map_or(9, |w| w)));
                fs::write(&beside, p.jpeg(74)?).and_then(|_| fs::rename(&beside, &out)).map_err(|e| format!("disk: {e}"))?;
            }
            self.update(path, |r| r.pages = Some(book.len()));
            Ok::<_, String>(out)
        })();
        if let Some(m) = &making { let _ = fs::remove_file(m); }
        made.inspect_err(|e| {
            // Blame the file only if the collection itself is still there, and it is not our own disk that is full.
            let there = self.root(path).is_some_and(|r| fs::read_dir(&r.path).is_ok_and(|mut d| d.next().is_some()));
            if there && !e.starts_with("disk") && File::open(&src).is_ok() {
                self.update(path, |r| r.unreadable = Some(true));
                eprintln!("unreadable: {path}: {e}");
            }
        }).ok()
    }

    /// A comic so damaged that it brings the whole program down must not do so for ever: the second time, it is passed over.
    fn after_a_crash(&self) {
        let file = self.data.join("crashes.json");
        let mut times: HashMap<String, u32> = load(&file).unwrap_or_default();
        let mut any = false;
        for w in 0..2 {
            let m = self.data.join(format!("making-{w}"));
            let Ok(p) = fs::read_to_string(&m) else { continue };
            let _ = fs::remove_file(m);
            any = true;
            let n = times.entry(p.clone()).or_default();
            *n += 1;
            if *n > 1 { eprintln!("unreadable: {p}: it stopped the server twice"); self.update(&p, |r| r.unreadable = Some(true)) }
        }
        if any { let _ = save(&times, &file, false); }
    }

    /// Scan, then make every missing cover quietly, giving way to whatever is on screen.
    pub fn start_background_work(self: &Arc<Self>) {
        self.after_a_crash();
        for worker in 0..2usize {
            let me = self.clone();
            std::thread::spawn(move || {
                if worker == 0 { me.scan(false) }
                loop {
                    if me.stopped() { return }
                    let mut todo: Vec<String> = {
                        let s = lock(&me.state);
                        if s.scanning { vec![] } else {
                            s.files.iter().filter(|(p, r)| r.pages.is_none() && r.unreadable != Some(true) && !s.offline.iter().any(|o| names::is_inside(p, o))).map(|(p, _)| p.clone()).collect()
                        }
                    };
                    todo.sort_unstable();
                    let mut saved = Instant::now();
                    for p in todo.into_iter().skip(worker).step_by(2) {
                        loop {
                            let s = lock(&me.state);
                            if s.stopped { return }
                            if s.waiting == 0 { break }
                            drop(s);
                            std::thread::sleep(Duration::from_millis(100));
                        }
                        if me.record(&p).is_some_and(|r| r.pages.is_none()) { me.cover_at(&p, Some(worker)); }
                        if saved.elapsed().as_secs() > 60 { me.save_index(); saved = Instant::now() }
                    }
                    me.save_index();
                    std::thread::sleep(Duration::from_secs(5));
                }
            });
        }
    }
}

fn progress<'a>(s: &'a State, path: &str) -> Option<&'a Progress> { s.progress.get(s.files.get(path)?.id.as_ref()?) }
fn next(s: &State, path: &str) -> Option<String> {
    let c = &s.folders.get(names::parent(path))?.comics;
    c.get(c.iter().position(|x| x == path)? + 1).cloned()
}

/// One list per library folder, so adding or removing a folder does not disturb the others.
fn index_file(data: &Path, r: &Root) -> PathBuf {
    let h = r.path.to_string_lossy().bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ b as u64).wrapping_mul(0x100_0000_01b3));
    data.join(format!("index-{h:x}.json"))
}

fn walk(dir: &Path, rel: &str, top: bool, old: &HashMap<String, Record>, out: &mut HashMap<String, Record>, ok: &mut bool, depth: u32) {
    let keep = |under: &str, out: &mut HashMap<String, Record>| out.extend(old.iter().filter(|(p, _)| names::is_inside(p, under)).map(|(p, r)| (p.clone(), r.clone())));
    let Ok(items) = fs::read_dir(dir) else {
        // One unreadable folder: keep what was known below it.
        if top { *ok = false } else { keep(rel, out) }
        return;
    };
    for e in items {
        let Ok(e) = e else { if top { *ok = false } else { keep(rel, out) } return };
        let Some(name) = e.file_name().to_str().map(String::from) else { continue };
        if name.starts_with('.') { continue }
        let path = names::join(rel, &name);
        // Follows links, as a file window does. The depth stops a folder that links to itself.
        let Ok(m) = fs::metadata(e.path()) else { if let Some(r) = old.get(&path) { out.insert(path, r.clone()); } continue };
        if m.is_dir() {
            if depth < 40 { walk(&e.path(), &path, false, old, out, ok, depth + 1) }
        } else if names::is_comic(&name) {
            let mtime = m.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0.0, |d| d.as_secs_f64());
            out.insert(path, Record { size: m.len() as i64, mtime, ..Default::default() });
        }
    }
}

fn build<'a>(paths: impl Iterator<Item = &'a String>, roots: &[Root]) -> HashMap<String, Arc<Folder>> {
    let mut all: HashMap<String, Folder> = HashMap::from([(String::new(), Folder::default())]);
    fn ensure(all: &mut HashMap<String, Folder>, p: &str) {
        if all.contains_key(p) { return }
        all.insert(p.into(), Folder { path: p.into(), ..Default::default() });
        let up = names::parent(p);
        ensure(all, up);
        all.get_mut(up).expect("just made").folders.push(p.into());
    }
    for r in roots { ensure(&mut all, &r.name) } // shown even while empty
    for f in paths {
        let mut p = names::parent(f);
        ensure(&mut all, p);
        all.get_mut(p).expect("just made").comics.push(f.clone());
        loop {
            all.get_mut(p).expect("has its parents").count += 1;
            if p.is_empty() { break }
            p = names::parent(p);
        }
    }
    for f in all.values_mut() { names::sort_like_files(&mut f.folders); names::sort_like_files(&mut f.comics) }
    fn cover(all: &HashMap<String, Folder>, p: &str) -> Option<String> {
        let f = &all[p];
        f.comics.first().cloned().or_else(|| f.folders.iter().find_map(|s| cover(all, s)))
    }
    let covers: Vec<_> = all.keys().map(|p| (p.clone(), cover(&all, p))).collect();
    for (p, c) in covers { all.get_mut(&p).expect("same keys").cover = c }
    all.into_iter().map(|(p, f)| (p, Arc::new(f))).collect()
}

/// Size plus the first and last 64 KB: cheap over a network, and a RAR or ZIP keeps its page names and checksums there.
pub fn fingerprint(p: &Path) -> Option<String> {
    let mut f = File::open(p).ok()?;
    let size = f.metadata().ok().filter(|m| m.is_file() && m.len() > 0)?.len();
    let (mut h, mut b) = (Sha256::new(), Vec::new());
    h.update(format!("{size}|"));
    Read::by_ref(&mut f).take(65536).read_to_end(&mut b).ok()?;
    h.update(&b);
    if size > 65536 {
        b.clear();
        f.seek(SeekFrom::Start(65536.max(size - 65536))).ok()?;
        f.take(65536).read_to_end(&mut b).ok()?;
        h.update(&b);
    }
    Some(h.finalize()[..16].iter().map(|b| format!("{b:02x}")).collect())
}
