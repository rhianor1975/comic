//! Just enough of a web server for a browser at home.
use crate::api::{Api, Request, Response};
use std::io::Read;
use std::net::IpAddr;
use std::sync::{Arc, atomic::{AtomicBool, Ordering}};
use std::thread::JoinHandle;
use std::time::Duration;
use tiny_http::{Header, Method, Server};

/// Answers until it is dropped, then lets go of the port.
pub struct Running(Arc<AtomicBool>, Vec<JoinHandle<()>>);
impl Drop for Running {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
        for t in self.1.drain(..) { let _ = t.join(); }
    }
}

pub fn start(api: &Arc<Api>) -> crate::Result<Running> {
    let c = api.config();
    let server = Arc::new(Server::http((if c.lan { "0.0.0.0" } else { "127.0.0.1" }, c.port)).map_err(|e| e.to_string())?);
    let stop = Arc::new(AtomicBool::new(false));
    let threads = (0..16).map(|_| {
        let (server, api, stop) = (server.clone(), api.clone(), stop.clone());
        std::thread::spawn(move || while !stop.load(Ordering::Relaxed) {
            let Ok(Some(r)) = server.recv_timeout(Duration::from_millis(500)) else { continue };
            // Whatever goes wrong with one request, the others go on.
            let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| answer(r, &api, c.lan)));
        })
    }).collect();
    Ok(Running(stop, threads))
}

/// Answers for ever. The port can still be held for a moment after a restart, so a refusal is tried again.
pub fn serve(api: Arc<Api>, ready: impl FnOnce()) -> ! {
    let mut said = false;
    let _running = loop {
        match start(&api) {
            Ok(r) => break r,
            Err(e) => {
                if !said { eprintln!("port {} is not available, trying again: {e}", api.config().port); said = true }
                std::thread::sleep(Duration::from_secs(2));
            }
        }
    };
    ready();
    loop { std::thread::park() }
}

fn header(r: &tiny_http::Request, name: &'static str) -> String {
    r.headers().iter().find(|h| h.field.equiv(name)).map_or(String::new(), |h| h.value.to_string())
}

fn answer(mut r: tiny_http::Request, api: &Api, lan: bool) {
    let a = match read(&mut r, lan) { Ok(q) => api.handle(&q), Err(e) => e };
    let h = |k: &str, v: &str| Header::from_bytes(k, v).expect("plain text");
    let keep = if a.keep && a.status == 200 { "private, max-age=31536000, immutable" } else { "no-store" };
    let mut out = tiny_http::Response::from_data(a.body).with_status_code(a.status).with_header(h("Content-Type", a.kind))
        .with_header(h("Cache-Control", keep)).with_header(h("X-Content-Type-Options", "nosniff")).with_chunked_threshold(usize::MAX);
    if let Some(c) = a.cookie { out.add_header(h("Set-Cookie", &c)) }
    let _ = r.respond(out);
}

fn read(r: &mut tiny_http::Request, lan: bool) -> Result<Request, Response> {
    let host = header(r, "Host");
    let name = host.rsplit_once(':').map_or(host.as_str(), |h| h.0);
    let local = matches!(name, "127.0.0.1" | "localhost");
    // Without this another web page could reach a this-computer-only server through a trick domain name.
    if !lan && !local { return Err(Response::error(403, "This server only answers on this computer")) }
    let post = match r.method() {
        Method::Get | Method::Head => false,
        Method::Post => true,
        _ => return Err(Response::error(405, "Not supported")),
    };
    // Other sites cannot send this type without asking permission first, which we never give.
    if post && !header(r, "Content-Type").starts_with("application/json") { return Err(Response::error(415, "JSON only")) }
    let from_here = local && r.remote_addr().is_some_and(|a| match a.ip() { IpAddr::V4(a) => a.is_loopback(), IpAddr::V6(a) => a.is_loopback() });
    let mut body = vec![];
    if post {
        if r.as_reader().take(1_000_001).read_to_end(&mut body).is_err() || body.len() > 1_000_000 { return Err(Response::error(413, "Too long")) }
    }
    let cookies = header(r, "Cookie");
    Ok(Request { post, cookies, body, from_here, ..parse(r.url()) })
}

/// The path and query of an address.
pub fn parse(url: &str) -> Request {
    let (path, q) = url.split_once('?').unwrap_or((url, ""));
    let query = q.split('&').filter(|p| !p.is_empty()).map(|p| { let (k, v) = p.split_once('=').unwrap_or((p, "")); (decode(k), decode(v)) }).collect();
    Request { path: decode(path), query, ..Default::default() }
}

fn decode(s: &str) -> String {
    let b = s.as_bytes();
    let (mut out, mut i) = (Vec::with_capacity(b.len()), 0);
    while i < b.len() {
        let hex = |i: usize| b.get(i).and_then(|c| (*c as char).to_digit(16));
        if let (b'%', Some(x), Some(y)) = (b[i], hex(i + 1), hex(i + 2)) { out.push((x * 16 + y) as u8); i += 3 } else { out.push(b[i]); i += 1 }
    }
    String::from_utf8_lossy(&out).into()
}
