//! Whole-library checks with small made-up comics.
use engine::{api::{Api, Config, Request, Response}, book::Book, http, names, panels, picture::Picture, reader::{Answer, Reader}};
use serde_json::{Value, json};
use std::{fs, path::{Path, PathBuf}, sync::Arc, time::Duration};

fn folder(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("comics-check-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

/// A white page with black boxes for panels.
fn page(boxes: &[(usize, usize, usize, usize)]) -> Vec<u8> {
    let (w, h) = (300, 450);
    let mut rgb = vec![255u8; w * h * 3];
    for (x, y, bw, bh) in boxes { for v in *y..y + bh { for u in *x..x + bw { for c in 0..3 { rgb[(v * w + u) * 3 + c] = 40 + (u * v % 90) as u8 } } } }
    Picture { w, h, rgb }.jpeg(92).unwrap()
}

fn zip(files: &[(&str, Vec<u8>)], list: bool) -> Vec<u8> {
    let (mut out, mut dir) = (vec![], vec![]);
    for (n, d) in files {
        let at = out.len() as u32;
        let mut h = vec![0u8; 26];
        h[..4].copy_from_slice(b"PK\x03\x04");
        h[18..22].copy_from_slice(&(d.len() as u32).to_le_bytes());
        h[22..26].copy_from_slice(&(d.len() as u32).to_le_bytes());
        h.extend((n.len() as u16).to_le_bytes());
        h.extend([0, 0]);
        out.extend(&h);
        out.extend(n.as_bytes());
        out.extend(d);
        dir.extend(b"PK\x01\x02\0\0");
        dir.extend(&h[4..30]);
        dir.extend([0u8; 10]);
        dir.extend([0u8; 0]);
        dir.extend(at.to_le_bytes());
        dir.extend(n.as_bytes());
    }
    if list {
        let at = out.len() as u32;
        out.extend(&dir);
        out.extend(b"PK\x05\x06\0\0\0\0");
        out.extend((files.len() as u16).to_le_bytes());
        out.extend((files.len() as u16).to_le_bytes());
        out.extend((dir.len() as u32 + 20).to_le_bytes()); // wrong, as in some real ones
        out.extend(at.to_le_bytes());
        out.extend([0, 0]);
    }
    out
}

fn three() -> Vec<(&'static str, Vec<u8>)> { vec![("p10.jpg", page(&[(10, 10, 280, 430)])), ("p2.jpg", page(&[])), ("p1.jpg", page(&[(10, 10, 130, 200), (160, 10, 130, 200), (10, 230, 280, 210)]))] }

fn get(a: &Api, url: &str) -> Response { a.handle(&http::parse(url)) }
fn post(a: &Api, url: &str, b: Value, cookies: &str, from_here: bool) -> Response {
    a.handle(&Request { post: true, body: b.to_string().into(), cookies: cookies.into(), from_here, ..http::parse(url) })
}
fn read(r: Response) -> Value { serde_json::from_slice(&r.body).unwrap() }
fn wait(a: &Arc<Api>, comics: u64) {
    for _ in 0..200 {
        let s = read(get(a, "/api/status"));
        if s["total"] == comics && s["scanning"] == false && s["covered"].as_u64().unwrap() + s["unreadable"].as_u64().unwrap() == comics { return }
        std::thread::sleep(Duration::from_millis(100));
    }
    panic!("the library never settled: {}", read(get(a, "/api/status")));
}
fn start(data: &Path, folders: &[&Path]) -> Arc<Api> {
    Api::new(data, Config { folders: folders.iter().map(|f| f.to_string_lossy().into()).collect(), ..Default::default() })
}

#[test]
fn order_of_names() {
    let mut v: Vec<String> = ["Hulk 10", "hulk 2", "Água", "avó 3", "Zorro", "(1990) X"].map(String::from).into();
    names::sort_like_files(&mut v);
    assert_eq!(v, ["(1990) X", "Água", "avó 3", "hulk 2", "Hulk 10", "Zorro"]);
}

#[test]
fn zips_with_faults() {
    let d = folder("zips");
    for (name, bytes) in [("good.cbz", zip(&three(), true)), ("cut.cbz", zip(&three(), false)), ("front.cbz", [b"some words first".to_vec(), zip(&three(), true)].concat())] {
        fs::write(d.join(name), bytes).unwrap();
        let b = Book::open(&d.join(name)).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert_eq!((0..b.len()).map(|i| b.name(i)).collect::<Vec<_>>(), ["p1.jpg", "p2.jpg", "p10.jpg"], "{name}");
        for i in 0..3 { assert_eq!(b.picture(i, 100).unwrap().h, 100, "{name}") }
    }
    for junk in [&b""[..], b"PK", b"Rar!\x1a\x07\x00nothing", b"7z\xBC\xAF\x27\x1Cxx", b"%PDF-1.4 nothing", b"PK\x05\x06\0\0\0\0\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\0\0"] {
        fs::write(d.join("junk.cbr"), junk).unwrap();
        assert!(Book::open(&d.join("junk.cbr")).is_err());
    }
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn comics_inside_an_archive() {
    let d = folder("packed");
    let inner = zip(&three(), true);
    fs::write(d.join("a.zip"), zip(&[("Hulk 10.cbz", inner.clone()), ("notes.txt", b"hello".to_vec()), ("bad.cbr", b"no".to_vec()), ("Hulk 2.cbz", inner)], true)).unwrap();
    let b = Book::open(&d.join("a.zip")).unwrap();
    assert_eq!((b.len(), b.name(0), b.name(5)), (6, "Hulk 2/p1.jpg", "Hulk 10/p10.jpg"));
    assert!(b.picture(5, 200).is_ok());
    fs::write(d.join("b.zip"), zip(&[("notes.txt", b"hello".to_vec())], true)).unwrap();
    assert!(Book::open(&d.join("b.zip")).is_err());
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn panels_and_their_order() {
    let p = Picture::open(&page(&[(10, 10, 130, 200), (160, 10, 130, 200), (10, 230, 280, 210)])).unwrap();
    let (a, b) = (panels::find(&p, false), panels::find(&p, true));
    assert_eq!((a.len(), b.len()), (3, 3));
    assert!(a[0].x < 0.1 && a[1].x > 0.4 && a[2].y > 0.4);
    assert!(b[0].x > 0.4 && b[1].x < 0.1 && b[2].y > 0.4);
}

#[test]
fn a_library() {
    let (d, data, other) = (folder("lib"), folder("data"), folder("other"));
    fs::create_dir_all(d.join("Hulk/Anual")).unwrap();
    fs::create_dir_all(d.join(".hidden")).unwrap();
    for (n, extra) in [("Hulk/Hulk 2.cbz", 1), ("Hulk/Hulk 10.cbz", 2), ("Hulk/Anual/Avó.cbz", 3), (".hidden/x.cbz", 4)] {
        fs::write(d.join(n), [zip(&three(), true), vec![0; extra]].concat()).unwrap();
    }
    fs::write(d.join("Hulk/bad.cbr"), b"not a comic").unwrap();
    let a = start(&data, &[&d]);
    wait(&a, 4);
    let f = read(get(&a, "/api/folder?path=Hulk"));
    assert_eq!(f["comics"].as_array().unwrap().iter().map(|c| c["name"].as_str().unwrap()).collect::<Vec<_>>(), ["bad", "Hulk 2", "Hulk 10"]);
    assert_eq!(f["comics"][0]["unreadable"], true);
    assert_eq!(read(get(&a, "/api/search?q=AVO"))["comics"][0]["path"], "Hulk/Anual/Avó.cbz");
    assert_eq!(get(&a, "/cover?path=Hulk%2FHulk%202.cbz").kind, "image/jpeg");
    let c = read(get(&a, "/api/comic?path=Hulk%2FHulk%202.cbz"));
    assert_eq!((c["pages"].as_u64(), c["next"]["name"].as_str()), (Some(3), Some("Hulk 10")));
    for look in 0..4 { assert_eq!(get(&a, &format!("/page?path=Hulk%2FHulk%202.cbz&n=0&look={look}")).kind, "image/jpeg") }
    assert_eq!(read(get(&a, "/api/panels?path=Hulk%2FHulk%202.cbz&n=0")).as_array().unwrap().len(), 3);
    // Nothing outside the library
    for p in ["../data/config.json", "/etc/passwd", ".hidden/x.cbz", "Hulk/../Hulk/Hulk 2.cbz"] { assert_ne!(get(&a, &format!("/page?path={p}&n=0")).status, 200, "{p}") }
    // Your place, which follows a comic that moves
    post(&a, "/api/progress", json!({"path": "Hulk/Hulk 2.cbz", "page": 1, "pages": 3}), "", false);
    assert_eq!(read(get(&a, "/api/folder?path="))["continue"]["name"], "Hulk 2");
    fs::rename(d.join("Hulk/Hulk 2.cbz"), d.join("Moved.cbz")).unwrap();
    post(&a, "/api/refresh", json!({}), "", false);
    wait(&a, 4);
    assert_eq!(read(get(&a, "/api/folder?path="))["comics"][0]["page"], 1);
    post(&a, "/api/progress", json!({"path": "Hulk/Hulk 10.cbz", "page": 2, "pages": 3}), "", false);
    assert_eq!(read(get(&a, "/api/folder?path=Hulk"))["comics"][1]["finished"], true);
    // The drive goes away and comes back
    fs::rename(&d, d.with_extension("away")).unwrap();
    post(&a, "/api/refresh", json!({}), "", false);
    let s = read(get(&a, "/api/status"));
    assert_eq!((s["total"].as_u64(), s["offline"].as_array().unwrap().len()), (Some(4), 1));
    fs::rename(d.with_extension("away"), &d).unwrap();
    // A second folder, only from this computer
    let add = json!({"add": other.to_string_lossy()});
    assert_eq!(post(&a, "/api/folders", add.clone(), "", false).status, 403);
    fs::write(other.join("New.cbz"), zip(&three(), true)).unwrap();
    assert_eq!(post(&a, "/api/folders", add.clone(), "", true).status, 200);
    assert_eq!(post(&a, "/api/folders", add, "", true).status, 422);
    wait(&a, 5);
    assert_eq!(read(get(&a, "/api/tree"))[""]["folders"].as_array().unwrap().len(), 2);
    assert!(!read(get(&a, "/api/settings"))["folders"][0].as_str().unwrap().contains('/'));
    a.stop();
    // Everything is still there after a restart
    let again = Api::new(&data, Api::load_config(&data));
    assert_eq!(read(get(&again, "/api/status"))["total"], 5);
    again.stop();
    for x in [d, data, other] { fs::remove_dir_all(x).unwrap() }
}

#[test]
fn passwords() {
    let (d, data) = (folder("pw-lib"), folder("pw-data"));
    let a = start(&data, &[&d]);
    let set = |b, c: &str| post(&a, "/api/password", b, c, false);
    assert_eq!(set(json!({"new": "abc"}), "").status, 422);
    let r = set(json!({"new": "avó 123"}), "");
    let cookie = r.cookie.unwrap().split(';').next().unwrap().to_string();
    assert_eq!((get(&a, "/api/status").status, get(&a, "/cover?path=x").status, get(&a, "/").status), (401, 401, 200));
    assert_eq!(post(&a, "/api/login", json!({"password": "avo\u{301} 123"}), "", false).status, 200);
    assert_eq!(post(&a, "/api/login", json!({"password": "wrong"}), "", false).status, 403);
    assert_eq!(a.handle(&Request { cookies: format!("other=1; {cookie}"), ..http::parse("/api/status") }).status, 200);
    let saved = fs::read_to_string(data.join("config.json")).unwrap();
    assert!(!saved.contains("123"));
    #[cfg(unix)]
    assert_eq!(std::os::unix::fs::PermissionsExt::mode(&fs::metadata(data.join("config.json")).unwrap().permissions()) & 0o777, 0o600);
    assert_eq!(set(json!({"current": "wrong", "new": ""}), &cookie).status, 403);
    assert_eq!(set(json!({"current": "avó 123", "new": ""}), &cookie).status, 200);
    assert_eq!(get(&a, "/api/status").status, 200);
    a.stop();
    // As the Mac app writes it
    let mac: Config = serde_json::from_value(json!({"folders": ["/x"], "port": 7788, "lan": true, "password": {"salt": "AAECAwQFBgcICQoLDA0ODw==", "hash": "AAAA", "ticket": "t"}})).unwrap();
    assert!(mac.lan && !mac.password.unwrap().opens("x"));
    for x in [d, data] { fs::remove_dir_all(x).unwrap() }
}

#[test]
fn the_reader_remembers() {
    let d = folder("reader");
    let (books, data) = (d.join("books"), d.join("data"));
    fs::create_dir_all(books.join("Loose pictures")).unwrap();
    for (i, n) in ["B 2.cbz", "B 10.cbz", "B 1.cbz", "notes.txt"].iter().enumerate() {
        let mut p = three();
        p.push(("extra.txt", vec![i as u8; 9]));
        fs::write(books.join(n), zip(&p, true)).unwrap();
    }
    for (n, p) in three() { fs::write(books.join("Loose pictures").join(n), p).unwrap() }
    let at = |n: &str| books.join(n).to_string_lossy().into_owned();
    let ask = |r: &Reader, what: &str, a: Value| match r.call(what, &a).unwrap() { Answer::Json(v) => v, Answer::Bytes(k, _) => json!(k) };
    let r = Reader::new(&data, Some(books.join("B 1.cbz")));
    assert_eq!(ask(&r, "start", json!({}))["open"], at("B 1.cbz"));
    let b = ask(&r, "open", json!({"path": at("B 2.cbz")}));
    assert_eq!((&b["name"], &b["pages"], &b["page"]), (&json!("B 2"), &json!(3), &json!(0)));
    let side = ask(&r, "beside", json!({"path": at("B 2.cbz")}));
    assert_eq!((&side["prev"]["name"], &side["next"]["name"]), (&json!("B 1"), &json!("B 10")));
    assert_eq!(ask(&r, "page", json!({"id": b["id"], "n": 0, "look": 0})), "image/jpeg");
    assert_eq!(ask(&r, "panels", json!({"id": b["id"], "n": 0, "rtl": false})).as_array().unwrap().len(), 3);
    ask(&r, "progress", json!({"id": b["id"], "page": 1}));
    ask(&r, "pref", json!({"key": "mode", "value": "panel"}));
    // A page of a comic since closed is refused, not taken from the wrong one.
    ask(&r, "open", json!({"path": at("Loose pictures")}));
    assert!(r.call("page", &json!({"id": b["id"], "n": 0, "look": 0})).is_err());
    assert!(ask(&r, "beside", json!({"path": at("Loose pictures")}))["next"].is_null());

    // Next time, renamed: the same place.
    fs::rename(at("B 2.cbz"), at("Renamed.cbz")).unwrap();
    let r = Reader::new(&data, None);
    assert_eq!(ask(&r, "start", json!({}))["prefs"]["mode"], "panel");
    let b = ask(&r, "open", json!({"path": at("Renamed.cbz")}));
    assert_eq!(b["page"], 1);
    // Finished stays finished until a page is turned.
    let place = |p: usize| { ask(&r, "progress", json!({"id": b["id"], "page": p})); ask(&r, "recent", json!({}))[0]["finished"].clone() };
    assert_eq!([place(2), place(0), place(1)], [json!(true), json!(true), json!(false)]);
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn the_port_is_let_go() {
    let d = folder("port");
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let api = Api::new(&d, Config { port, ..Config::default() });
    let there = || std::net::TcpStream::connect(("127.0.0.1", port)).is_ok();
    let first = http::start(&api).unwrap();
    assert!(there());
    assert!(http::start(&api).is_err());
    drop(first);
    assert!(!there());
    api.set_lan(true).unwrap();
    let _again = http::start(&api).unwrap();
    assert!(there());
    fs::remove_dir_all(d).unwrap();
}
