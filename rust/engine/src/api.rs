//! Turns browser requests into library answers. Comic's own window uses the same ones.
use crate::book::Book;
use crate::library::{self, Library, Record};
use crate::password::{self, Lock};
use crate::{Result, lock, names, panels};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

const PAGE: &str = include_str!("page.html");

#[derive(Default)]
pub struct Request {
    pub post: bool,
    pub path: String,
    pub query: HashMap<String, String>,
    pub cookies: String,
    pub body: Vec<u8>,
    /// Sent from the computer the server runs on.
    pub from_here: bool,
}

pub struct Response { pub status: u16, pub kind: &'static str, pub body: Vec<u8>, pub keep: bool, pub cookie: Option<String> }
impl Response {
    fn new(kind: &'static str, body: Vec<u8>, keep: bool) -> Response { Response { status: 200, kind, body, keep, cookie: None } }
    pub fn error(status: u16, why: &str) -> Response { Response { status, ..json!({"error": why}).into() } }
    fn with(mut self, cookie: String) -> Response { self.cookie = Some(cookie); self }
}
impl From<Value> for Response { fn from(v: Value) -> Response { Response::new("application/json", v.to_string().into_bytes(), false) } }

#[derive(Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Config {
    pub folders: Vec<String>,
    pub port: u16,
    /// Open to the home network, not only to this computer.
    pub lan: bool,
    #[serde(skip_serializing_if = "Option::is_none")] pub password: Option<Lock>,
}
impl Default for Config { fn default() -> Config { Config { folders: vec![], port: 7788, lan: false, password: None } } }

pub struct Api {
    data: PathBuf,
    config: Mutex<Config>,
    library: Mutex<Option<Arc<Library>>>,
    wrong: Mutex<Vec<Instant>>,
    open: Mutex<Vec<(String, Arc<Book>)>>, // most recent last
}

impl Api {
    pub fn new(data: &Path, config: Config) -> Arc<Api> {
        let a = Arc::new(Api { data: data.into(), config: Mutex::new(config), library: Mutex::new(None), wrong: Default::default(), open: Default::default() });
        a.open_library();
        a
    }

    pub fn load_config(data: &Path) -> Config { library::load(&data.join("config.json")).unwrap_or_default() }
    pub fn config(&self) -> Config { lock(&self.config).clone() }
    pub fn library(&self) -> Option<Arc<Library>> { lock(&self.library).clone() }
    pub fn stop(&self) { if let Some(l) = self.library() { l.stop() } }

    fn change(&self, f: impl FnOnce(&mut Config)) -> Result<()> {
        let mut c = lock(&self.config);
        let mut new = c.clone();
        f(&mut new);
        library::save(&new, &self.data.join("config.json"), true).map_err(|e| format!("Could not save the settings: {e}"))?;
        *c = new;
        Ok(())
    }

    fn open_library(&self) {
        let folders: Vec<PathBuf> = self.config().folders.iter().map(PathBuf::from).collect();
        let mut now = lock(&self.library);
        if let Some(l) = now.take() { l.stop() }
        lock(&self.open).clear();
        if folders.is_empty() { return }
        let l = Library::open(&folders, &self.data);
        l.start_background_work();
        *now = Some(l);
    }

    pub fn add_folder(&self, folder: &str) -> Result<()> {
        let p = Path::new(folder.trim());
        if folder.trim().is_empty() || !p.is_absolute() { return Err("Type the whole path of the folder, from the very start".into()) }
        if !p.is_dir() { return Err("There is no folder there".into()) }
        let p = tidy(p);
        for f in self.config().folders {
            if p.starts_with(&f) || Path::new(&f).starts_with(&p) { return Err(format!("That is already covered by “{f}”")) }
        }
        self.change(|c| c.folders.push(p.to_string_lossy().into()))?;
        self.open_library();
        Ok(())
    }

    pub fn remove_folder(&self, folder: &str) -> Result<()> {
        self.change(|c| c.folders.retain(|f| f != folder))?;
        self.open_library();
        Ok(())
    }

    /// Takes effect when the web server is next started.
    pub fn set_lan(&self, on: bool) -> Result<()> { self.change(|c| c.lan = on) }
    /// For someone at the computer itself who has forgotten it.
    pub fn remove_password(&self) -> Result<()> { self.change(|c| c.password = None) }

    pub fn handle(&self, r: &Request) -> Response {
        let bad = || Response::error(400, "Bad request");
        let ok = || Response::from(json!({"ok": true}));
        let said = |x: Result<()>| x.map_or_else(|e| Response::error(422, &e), |_| ok());
        let body: Value = if r.post { serde_json::from_slice(&r.body).unwrap_or_default() } else { Value::Null };
        let words = |k: &str| body[k].as_str().unwrap_or("").to_string();
        if r.path == "/" { return Response::new("text/html; charset=utf-8", PAGE.into(), false) }
        let gate = self.config().password;
        if r.post && r.path == "/api/login" {
            let Some(g) = gate else { return ok() };
            return self.wrong_password(&words("password"), &g).unwrap_or_else(|| ok().with(g.cookie()));
        }
        if gate.as_ref().is_some_and(|g| !g.admits(&r.cookies)) { return Response::error(401, "Password needed") }
        match (r.post, r.path.as_str()) {
            (true, "/api/password") => {
                // Setting, changing or removing it needs the present one, even on a signed-in device.
                if let Some(p) = gate.and_then(|g| self.wrong_password(&words("current"), &g)) { return p }
                let new = words("new");
                if !new.is_empty() && new.chars().count() < 4 { return Response::error(422, "Use at least 4 characters") }
                let next = (!new.is_empty()).then(|| Lock::new(&new));
                let cookie = next.as_ref().map_or(password::SIGN_OUT.into(), Lock::cookie);
                if let Err(e) = self.change(|c| c.password = next) { return Response::error(500, &e) }
                lock(&self.wrong).clear();
                return ok().with(cookie);
            }
            (true, "/api/signout") => return ok().with(password::SIGN_OUT.into()),
            (false, "/api/settings") => {
                let f = self.config().folders;
                // Where things are on this computer is nobody else's business.
                let shown: Vec<_> = f.iter().map(|f| if r.from_here { f.clone() } else { library::folder_name(Path::new(f)) }).collect();
                return json!({"password": gate.is_some(), "folders": shown, "here": r.from_here}).into();
            }
            (true, "/api/folders") => {
                if !r.from_here { return Response::error(403, "Folders can only be changed on the computer running Comics Server") }
                return said(if body["add"].is_string() { self.add_folder(&words("add")) } else { self.remove_folder(&words("remove")) });
            }
            _ => {}
        }
        let Some(lib) = self.library() else {
            return if r.path == "/api/status" { json!({"noFolder": true}).into() } else { Response::error(503, "No comics folder chosen") };
        };
        let q = |k: &str| r.query.get(k).map_or("", String::as_str);
        let path = q("path");
        let answer = |x: Result<Response>| x.unwrap_or_else(|e| Response::error(422, &e));
        match (r.post, r.path.as_str()) {
            (false, "/api/status") => {
                let s = lib.status();
                json!({"total": s.total, "covered": s.covered, "unreadable": s.unreadable, "offline": s.offline, "scanning": s.scanning}).into()
            }
            (false, "/api/tree") => {
                Value::Object(lib.all_folders().iter().map(|f| (f.path.clone(), json!({"count": f.count, "folders": f.folders}))).collect()).into()
            }
            (false, "/api/folder") => {
                lib.scan_if_stale();
                let Some(f) = lib.folder(path) else { return Response::error(404, "That folder is no longer there") };
                let mut out = json!({"path": f.path, "folders": folders(&f.folders, &lib), "comics": comics(&f.comics, &lib)});
                if let Some(c) = lib.carry_on(path) { out["continue"] = comic(&c, &lib) }
                out.into()
            }
            (false, "/api/search") => {
                let (f, c) = lib.search(q("q"), path);
                let more = c.len().saturating_sub(600);
                json!({"folders": folders(&f, &lib), "comics": comics(&c[..c.len() - more], &lib), "more": more}).into()
            }
            (false, "/cover") => match lib.cover(path).and_then(|f| std::fs::read(f).ok()) {
                Some(d) => Response::new("image/jpeg", d, true),
                None => Response::error(404, "No cover"),
            },
            (false, "/api/comic") => answer(self.book(path, &lib).map(|b| {
                let mut out = comic(path, &lib);
                out["pages"] = b.len().into();
                if let Some(n) = lib.next(path) { out["next"] = comic(&n, &lib) }
                out.into()
            })),
            (false, "/page") => answer(self.page(path, q("n").parse().unwrap_or(0), q("look").parse().unwrap_or(0), &lib)),
            (false, "/api/panels") => answer((|| {
                let p = self.book(path, &lib)?.picture(q("n").parse().unwrap_or(0), 1800)?;
                Ok(json!(panels::find(&p, q("rtl") == "1").iter().map(|p| [p.x, p.y, p.w, p.h]).collect::<Vec<_>>()).into())
            })()),
            (true, "/api/progress") => match (body["path"].as_str(), body["page"].as_u64(), body["pages"].as_u64()) {
                (Some(p), Some(n), Some(t)) => { lib.set_progress(p, n as usize, t as usize); ok() }
                _ => bad(),
            },
            (true, "/api/mark") => match (body["path"].as_str(), body["read"].as_bool()) {
                (Some(p), Some(read)) => { lib.mark(p, read); ok() }
                _ => bad(),
            },
            (true, "/api/refresh") => { lib.scan(true); ok() }
            _ => Response::error(404, "Not found"),
        }
    }

    /// The answer to a wrong password. Twenty in five minutes and it stops listening for a while.
    fn wrong_password(&self, typed: &str, g: &Lock) -> Option<Response> {
        {
            let mut w = lock(&self.wrong);
            w.retain(|t| t.elapsed().as_secs() < 300);
            if w.len() >= 20 { return Some(Response::error(429, "Too many wrong passwords. Try again in five minutes.")) }
        }
        if g.opens(typed) { return None }
        lock(&self.wrong).push(Instant::now());
        Some(Response::error(403, "That's not the password"))
    }

    fn book(&self, path: &str, lib: &Library) -> Result<Arc<Book>> {
        let gone = || "That comic is no longer there".to_string();
        let file = lib.file(path).ok_or_else(gone)?;
        let key = format!("{path}|{}", version(&lib.record(path).ok_or_else(gone)?));
        {
            let mut o = lock(&self.open);
            if let Some(i) = o.iter().position(|b| b.0 == key) {
                let hit = o.remove(i);
                let b = hit.1.clone();
                o.push(hit);
                return Ok(b);
            }
        }
        let b = Arc::new(Book::open(&file)?);
        let mut o = lock(&self.open);
        o.push((key, b.clone()));
        if o.len() > 4 { o.remove(0); }
        Ok(b)
    }

    fn page(&self, path: &str, n: usize, look: u8, lib: &Library) -> Result<Response> {
        let b = self.book(path, lib)?;
        if n >= b.len() { return Ok(Response::error(404, "No such page")) }
        let (kind, d) = b.for_screen(n, look)?;
        Ok(Response::new(kind, d, true))
    }
}

/// Without the "\\?\" Windows puts in front, or a slash left at the end.
fn tidy(p: &Path) -> PathBuf {
    let full = p.canonicalize().unwrap_or_else(|_| p.into());
    let s = full.to_string_lossy();
    match s.strip_prefix(r"\\?\UNC\") { Some(r) => format!(r"\\{r}").into(), None => s.strip_prefix(r"\\?\").map_or(full.clone(), PathBuf::from) }
}

fn version(r: &Record) -> String { format!("{}-{}", r.size, r.mtime as i64) }

fn folders(list: &[String], lib: &Library) -> Vec<Value> {
    list.iter().filter_map(|p| {
        let f = lib.folder(p)?;
        let mut o = json!({"path": p, "name": names::base(p), "count": f.count});
        if let Some(c) = &f.cover { o["cover"] = c.as_str().into(); o["v"] = lib.record(c).map_or(String::new(), |r| version(&r)).into() }
        Some(o)
    }).collect()
}

fn comics(list: &[String], lib: &Library) -> Vec<Value> { list.iter().map(|p| comic(p, lib)).collect() }
fn comic(p: &str, lib: &Library) -> Value {
    let r = lib.record(p).unwrap_or_default();
    let mut o = json!({"path": p, "name": names::stem(p), "v": version(&r)});
    if r.unreadable == Some(true) { o["unreadable"] = true.into() }
    if let Some(g) = lib.progress(p) { o["page"] = g.page.into(); o["pages"] = g.pages.into(); o["finished"] = g.finished.into() }
    o
}
